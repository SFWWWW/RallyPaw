import 'dart:math' as math;

import '../../core/constants/court_constants.dart';
import '../models/detection_record.dart';
import '../models/point2d.dart';
import '../models/shot_analytics.dart';
import 'court_mapper.dart';

class _BallSample {
  const _BallSample({
    required this.recordIdx,
    required this.frame,
    required this.timeSec,
    required this.image,
    required this.interpolated,
    this.rallyId,
  });

  final int recordIdx;
  final int frame;
  final double timeSec;
  final Point2D image;
  final bool interpolated;
  final int? rallyId;
}

class _HitCandidate {
  const _HitCandidate({
    required this.sampleIdx,
    required this.score,
    required this.hitter,
    required this.outboundSpeed,
    required this.angleDeg,
  });

  final int sampleIdx;
  final double score;
  final PlayerSide hitter;
  final double outboundSpeed;
  final double angleDeg;
}

/// v1.02 技战术击球点与羽毛球落点轨迹分析引擎：
/// - 融合「速度方向突变 + 加速度脉冲 + 球员手腕/身体空间耦合」检测击球瞬间；
/// - 针对单目相机高空球视差，采用击球方脚点锚定 + 单应性深度约束还原球场 2D 击球点；
/// - 提取逐拍飞行轨迹段与末端触地/回球落点，并自动判定单/双打界内界外。
class ShotAnalyticsEngine {
  ShotAnalyticsEngine._();

  /// 从逐帧检测记录与球场单应性映射计算完整击球与落点统计。
  static ShotAnalyticsSummary analyze({
    required List<DetectionRecord> records,
    required CourtMapper courtMapper,
    double fps = 30.0,
    double minHitIntervalSec = 0.28,
  }) {
    if (records.isEmpty) return ShotAnalyticsSummary.empty;
    final safeFps = fps > 0 ? fps : 30.0;
    final courtPixelHeight = _estimateCourtPixelHeight(courtMapper);

    // 1. 按回合或大时间断层切分为连续轨迹段，并在段内插值极短丢球间隙（<= 3 帧记录）
    final segments = _extractContinuousBallSegments(
      records,
      safeFps: safeFps,
      maxGapSec: 0.65,
      maxInterpSteps: 3,
    );

    final allHits = <HitEvent>[];
    final allLandings = <LandingPoint>[];
    final allTrajectories = <ShuttleTrajectorySegment>[];

    for (final seg in segments) {
      if (seg.length < 3) continue;

      final hitsInSeg = _detectHitsInSegment(
        seg: seg,
        records: records,
        courtMapper: courtMapper,
        courtPixelHeight: courtPixelHeight,
        minHitIntervalSec: minHitIntervalSec,
      );

      final hitSampleIndices = <int>[];
      final hitEventsInSeg = <HitEvent>[];
      for (final cand in hitsInSeg) {
        final sample = seg[cand.sampleIdx];
        final upperCourt =
            _nearestPlayerCourt(records, sample.recordIdx, PlayerSide.upper);
        final lowerCourt =
            _nearestPlayerCourt(records, sample.recordIdx, PlayerSide.lower);

        final hitterCourt =
            cand.hitter == PlayerSide.upper ? upperCourt : lowerCourt;
        final hitCourt = _projectHitToCourt(
          ballImage: sample.image,
          courtMapper: courtMapper,
          hitterCourt: hitterCourt,
        );

        final evt = HitEvent(
          frame: sample.frame,
          timeSec: sample.timeSec,
          rallyId: sample.rallyId,
          hitter: cand.hitter,
          ballImage: sample.image,
          hitCourtPosition: hitCourt,
          upperPlayerCourt: upperCourt,
          lowerPlayerCourt: lowerCourt,
          outboundSpeedPxPerSec: cand.outboundSpeed,
          directionChangeDeg: cand.angleDeg,
          confidence: cand.score.clamp(0.0, 1.0),
        );
        hitSampleIndices.add(cand.sampleIdx);
        hitEventsInSeg.add(evt);
        allHits.add(evt);
      }

      // 2. 构建逐拍飞行轨迹段 + 中途回球落区 + 回合末端触地落点
      if (hitEventsInSeg.isEmpty) {
        // 未检测到显式击球拐点时，仍可将整段飞行的投影轨迹与末端落点纳入统计
        final terminalSample = _findTerminalLandingSample(seg, startIdx: 0);
        final landCourt = _clampOutlierCourt(
          courtMapper.imageToCourt(terminalSample.image, roundTo2Decimals: true),
        );
        final trajPts = _buildCourtArc(
          seg: seg,
          startIdx: 0,
          endIdx: seg.indexOf(terminalSample),
          courtMapper: courtMapper,
          startAnchor: _clampOutlierCourt(
            courtMapper.imageToCourt(seg.first.image, roundTo2Decimals: true),
          ),
          endAnchor: landCourt,
        );
        allTrajectories.add(ShuttleTrajectorySegment(
          rallyId: terminalSample.rallyId,
          startFrame: seg.first.frame,
          endFrame: terminalSample.frame,
          courtPoints: trajPts,
          landingPoint: landCourt,
          isTerminal: true,
        ));
        allLandings.add(_makeLandingPoint(
          sample: terminalSample,
          courtPos: landCourt,
          fromHitter: null,
          isTerminal: true,
        ));
        continue;
      }

      // 连续两拍之间：hit[k] -> hit[k+1]
      for (var k = 0; k < hitEventsInSeg.length - 1; k++) {
        final sIdx = hitSampleIndices[k];
        final eIdx = hitSampleIndices[k + 1];
        final curHit = hitEventsInSeg[k];
        final nextHit = hitEventsInSeg[k + 1];

        final arcPoints = _buildCourtArc(
          seg: seg,
          startIdx: sIdx,
          endIdx: eIdx,
          courtMapper: courtMapper,
          startAnchor: curHit.hitCourtPosition,
          endAnchor: nextHit.hitCourtPosition,
        );
        allTrajectories.add(ShuttleTrajectorySegment(
          rallyId: curHit.rallyId ?? nextHit.rallyId,
          startFrame: curHit.frame,
          endFrame: nextHit.frame,
          hitter: curHit.hitter,
          courtPoints: arcPoints,
          landingPoint: nextHit.hitCourtPosition,
          isTerminal: false,
        ));

        // 仅当球飞向对方半场时记录有效回球落区
        if (nextHit.hitter != curHit.hitter) {
          allLandings.add(_makeLandingPoint(
            sample: seg[eIdx],
            courtPos: nextHit.hitCourtPosition,
            fromHitter: curHit.hitter,
            isTerminal: false,
          ));
        }
      }

      // 最后一拍之后到轨迹结束 -> 回合末端落点（触地时 z≈0，单应性无高空视差）
      final lastIdx = hitSampleIndices.last;
      final lastHit = hitEventsInSeg.last;
      if (seg.length - 1 - lastIdx >= 2) {
        final terminalSample =
            _findTerminalLandingSample(seg, startIdx: lastIdx);
        final termIdx = seg.indexOf(terminalSample);
        final landCourt = _clampOutlierCourt(
          courtMapper.imageToCourt(terminalSample.image, roundTo2Decimals: true),
        );
        final arcPoints = _buildCourtArc(
          seg: seg,
          startIdx: lastIdx,
          endIdx: termIdx,
          courtMapper: courtMapper,
          startAnchor: lastHit.hitCourtPosition,
          endAnchor: landCourt,
        );
        allTrajectories.add(ShuttleTrajectorySegment(
          rallyId: lastHit.rallyId ?? terminalSample.rallyId,
          startFrame: lastHit.frame,
          endFrame: terminalSample.frame,
          hitter: lastHit.hitter,
          courtPoints: arcPoints,
          landingPoint: landCourt,
          isTerminal: true,
        ));
        allLandings.add(_makeLandingPoint(
          sample: terminalSample,
          courtPos: landCourt,
          fromHitter: lastHit.hitter,
          isTerminal: true,
        ));
      }
    }

    return ShotAnalyticsSummary(
      hitEvents: List<HitEvent>.unmodifiable(allHits),
      landingPoints: List<LandingPoint>.unmodifiable(allLandings),
      trajectories: List<ShuttleTrajectorySegment>.unmodifiable(allTrajectories),
    );
  }

  /// 提取连续球轨并线性补全极短丢球间隙。
  static List<List<_BallSample>> _extractContinuousBallSegments(
    List<DetectionRecord> records, {
    required double safeFps,
    required double maxGapSec,
    required int maxInterpSteps,
  }) {
    final segments = <List<_BallSample>>[];
    var current = <_BallSample>[];
    int? lastRawRecordIdx;
    _BallSample? lastRawSample;

    for (var i = 0; i < records.length; i++) {
      final rec = records[i];
      final ball = rec.shuttlecockImage;
      if (ball == null) continue;

      final timeSec = rec.timeSec ?? (rec.frame / safeFps);
      final sample = _BallSample(
        recordIdx: i,
        frame: rec.frame,
        timeSec: timeSec,
        image: ball,
        interpolated: false,
        rallyId: rec.rallyId,
      );

      if (lastRawSample != null) {
        final dt = sample.timeSec - lastRawSample.timeSec;
        final rallyChanged = sample.rallyId != null &&
            lastRawSample.rallyId != null &&
            sample.rallyId != lastRawSample.rallyId;
        final recGap = i - lastRawRecordIdx!;

        if (rallyChanged || dt > maxGapSec || dt <= 0) {
          if (current.length >= 3) {
            segments.add(current);
          }
          current = <_BallSample>[sample];
        } else {
          // 对 1..maxInterpSteps 帧的短缺口做线性插值，维持速度估计连续性
          if (recGap > 1 && recGap - 1 <= maxInterpSteps) {
            final steps = recGap;
            for (var s = 1; s < steps; s++) {
              final t = s / steps;
              final interpRecIdx = lastRawRecordIdx + s;
              final interpRec = records[interpRecIdx];
              current.add(_BallSample(
                recordIdx: interpRecIdx,
                frame: interpRec.frame,
                timeSec: lastRawSample.timeSec + dt * t,
                image: Point2D(
                  lastRawSample.image.x +
                      (sample.image.x - lastRawSample.image.x) * t,
                  lastRawSample.image.y +
                      (sample.image.y - lastRawSample.image.y) * t,
                ),
                interpolated: true,
                rallyId: interpRec.rallyId ?? sample.rallyId,
              ));
            }
          }
          current.add(sample);
        }
      } else {
        current = <_BallSample>[sample];
      }

      lastRawSample = sample;
      lastRawRecordIdx = i;
    }

    if (current.length >= 3) {
      segments.add(current);
    }
    return segments;
  }

  /// 在单个连续轨迹段中检测所有击球瞬间。
  static List<_HitCandidate> _detectHitsInSegment({
    required List<_BallSample> seg,
    required List<DetectionRecord> records,
    required CourtMapper courtMapper,
    required double courtPixelHeight,
    required double minHitIntervalSec,
  }) {
    final rawCandidates = <_HitCandidate>[];
    final proxRadius = math.max(90.0, courtPixelHeight * 0.36);
    final minSpeedPxPerSec = math.max(45.0, courtPixelHeight * 0.14);

    // 根据采样间隔自适应窗口跨度（30fps 下 k=2 约 67ms，15fps 下 k=1 约 67ms）
    final avgDt = (seg.last.timeSec - seg.first.timeSec) /
        math.max(1, seg.length - 1);
    final k = avgDt < 0.045 ? 2 : 1;

    for (var i = k; i < seg.length - k; i++) {
      final prev = seg[i - k];
      final cur = seg[i];
      final next = seg[i + k];

      final dtIn = cur.timeSec - prev.timeSec;
      final dtOut = next.timeSec - cur.timeSec;
      if (dtIn <= 1e-4 || dtOut <= 1e-4) continue;

      final vxIn = (cur.image.x - prev.image.x) / dtIn;
      final vyIn = (cur.image.y - prev.image.y) / dtIn;
      final vxOut = (next.image.x - cur.image.x) / dtOut;
      final vyOut = (next.image.y - cur.image.y) / dtOut;

      final speedIn = _hypot(vxIn, vyIn);
      final speedOut = _hypot(vxOut, vyOut);
      if (speedOut < minSpeedPxPerSec && speedIn < minSpeedPxPerSec) continue;

      // 线索 A：速度方向偏转角 & 垂直反转
      var angleDeg = 0.0;
      if (speedIn > 1e-3 && speedOut > 1e-3) {
        final cosTheta = ((vxIn * vxOut + vyIn * vyOut) / (speedIn * speedOut))
            .clamp(-1.0, 1.0);
        angleDeg = math.acos(cosTheta) * 180.0 / math.pi;
      }
      final vyReversed = (vyIn > 25 && vyOut < -25) || (vyIn < -25 && vyOut > 25);
      final angleScore = ((angleDeg - 30.0) / 95.0).clamp(0.0, 1.0);

      // 线索 B：速度矢量脉冲 / 加速突变
      final dv = _hypot(vxOut - vxIn, vyOut - vyIn);
      final accelScore = (dv / (courtPixelHeight * 1.4)).clamp(0.0, 1.0);
      final speedSurge = speedOut > speedIn * 1.35 && speedOut > minSpeedPxPerSec * 1.4;

      // 线索 C：与上下场球员手腕/身体的空间耦合
      final (hitter, playerDistPx) = _inferClosestPlayer(
        records: records,
        recordIdx: cur.recordIdx,
        ballImage: cur.image,
        courtMapper: courtMapper,
      );
      final proxScore = playerDistPx != null
          ? (1.0 - (playerDistPx / proxRadius)).clamp(0.0, 1.0)
          : 0.35;

      // 必须满足显著运动学拐点，避免平滑飞行弧顶被误判为击球
      // 注意：抛物线自然弧顶满足 vyIn < 0 -> vyOut > 0（上升转下落，重力加速度较小且远离球员）
      final isNaturalApex = vyIn < -15 &&
          vyOut > 15 &&
          !speedSurge &&
          proxScore < 0.40 &&
          dv < courtPixelHeight * 0.9;
      if (isNaturalApex) continue;

      final kinematicPass = angleDeg >= 40.0 ||
          (vyReversed && speedOut >= minSpeedPxPerSec) ||
          (speedSurge && proxScore >= 0.45);
      if (!kinematicPass) continue;

      final score = (angleScore * 0.45) +
          (accelScore * 0.25) +
          (proxScore * 0.30) +
          (vyReversed ? 0.12 : 0.0);

      if (score >= 0.46) {
        rawCandidates.add(_HitCandidate(
          sampleIdx: i,
          score: score.clamp(0.0, 1.0),
          hitter: hitter,
          outboundSpeed: speedOut,
          angleDeg: angleDeg,
        ));
      }
    }

    if (rawCandidates.isEmpty) return const [];

    // 时间维度非极大值抑制（NMS）：同一次击球窗口内保留得分最高帧
    rawCandidates.sort((a, b) => b.score.compareTo(a.score));
    final kept = <_HitCandidate>[];
    for (final cand in rawCandidates) {
      final t = seg[cand.sampleIdx].timeSec;
      final tooClose = kept.any(
        (k) => (seg[k.sampleIdx].timeSec - t).abs() < minHitIntervalSec,
      );
      if (!tooClose) {
        kept.add(cand);
      }
    }
    kept.sort((a, b) => a.sampleIdx.compareTo(b.sampleIdx));
    return kept;
  }

  /// 判定距离羽毛球最近的击球方（优先比对手腕，其次身体中心，最后回退球场半场）。
  static (PlayerSide, double?) _inferClosestPlayer({
    required List<DetectionRecord> records,
    required int recordIdx,
    required Point2D ballImage,
    required CourtMapper courtMapper,
  }) {
    final rec = _nearestRecordWithPlayers(records, recordIdx);
    double? distToPlayer(PlayerFrameRecord player) {
      final anchors = <Point2D>[];
      if (player.leftHand != null) anchors.add(player.leftHand!);
      if (player.rightHand != null) anchors.add(player.rightHand!);
      if (player.image != null) {
        anchors.add(player.image!);
        // 近似估算上半身躯干位置（脚点上方偏移）
        anchors.add(Point2D(player.image!.x, player.image!.y - 55.0));
      }
      if (anchors.isEmpty) return null;
      var best = double.infinity;
      for (final a in anchors) {
        final d = a.distanceTo(ballImage);
        if (d < best) best = d;
      }
      return best;
    }

    final dUpper = distToPlayer(rec.upperPlayer);
    final dLower = distToPlayer(rec.lowerPlayer);

    if (dUpper != null && dLower != null) {
      return dUpper <= dLower
          ? (PlayerSide.upper, dUpper)
          : (PlayerSide.lower, dLower);
    }
    if (dUpper != null) return (PlayerSide.upper, dUpper);
    if (dLower != null) return (PlayerSide.lower, dLower);

    // 若两人都未检出姿态，依据球像素 Y 与球场中线判断半场
    return ballImage.y < courtMapper.midHeight
        ? (PlayerSide.upper, null)
        : (PlayerSide.lower, null);
  }

  /// 在 ±2 帧邻域内获取指定半场球员的球场脚点坐标（兼容极速模式姿态跳帧或短暂遮挡）。
  static Point2D? _nearestPlayerCourt(
    List<DetectionRecord> records,
    int centerIdx,
    PlayerSide side,
  ) {
    Point2D? pick(int idx) {
      final r = records[idx];
      return side == PlayerSide.upper ? r.upperPlayer.court : r.lowerPlayer.court;
    }

    final exact = pick(centerIdx);
    if (exact != null) return exact;
    for (var offset = 1; offset <= 2; offset++) {
      if (centerIdx - offset >= 0) {
        final p = pick(centerIdx - offset);
        if (p != null) return p;
      }
      if (centerIdx + offset < records.length) {
        final p = pick(centerIdx + offset);
        if (p != null) return p;
      }
    }
    return null;
  }

  static DetectionRecord _nearestRecordWithPlayers(
    List<DetectionRecord> records,
    int centerIdx,
  ) {
    final cur = records[centerIdx];
    if (cur.upperPlayer.image != null || cur.lowerPlayer.image != null) {
      return cur;
    }
    for (var offset = 1; offset <= 2; offset++) {
      if (centerIdx - offset >= 0) {
        final r = records[centerIdx - offset];
        if (r.upperPlayer.image != null || r.lowerPlayer.image != null) {
          return r;
        }
      }
      if (centerIdx + offset < records.length) {
        final r = records[centerIdx + offset];
        if (r.upperPlayer.image != null || r.lowerPlayer.image != null) {
          return r;
        }
      }
    }
    return cur;
  }

  /// 单目高空视差修正：结合单应性球点与击球方脚点，避免高空杀球/高远球投影飞出底线。
  static Point2D _projectHitToCourt({
    required Point2D ballImage,
    required CourtMapper courtMapper,
    required Point2D? hitterCourt,
  }) {
    final raw = courtMapper.imageToCourt(ballImage, roundTo2Decimals: false);
    if (hitterCourt == null) {
      return _clampOutlierCourt(raw);
    }

    // 水平方向以球单应性为主（限制在击球者左右臂展 ±1.35m 范围），
    // 纵深方向（Y 轴受单目高度视差影响最大）以击球者脚点为强锚点柔和融合
    final blendedX =
        raw.x.clamp(hitterCourt.x - 1.35, hitterCourt.x + 1.35);
    final blendedY = (raw.y * 0.30 + hitterCourt.y * 0.70)
        .clamp(hitterCourt.y - 1.10, hitterCourt.y + 1.10);

    return Point2D(
      _round2(blendedX.clamp(-0.6, CourtConstants.courtWidth + 0.6)),
      _round2(blendedY.clamp(-0.6, CourtConstants.courtLength + 0.6)),
    );
  }

  /// 在回合末段定位触地落点帧（兼容上下半场：若末 3 帧出现向下触地后反弹则取反弹拐点，否则取最终落地帧）。
  static _BallSample _findTerminalLandingSample(
    List<_BallSample> seg, {
    required int startIdx,
  }) {
    if (seg.length - 1 - startIdx >= 3) {
      final n = seg.length;
      final a = seg[n - 3].image.y;
      final b = seg[n - 2].image.y;
      final c = seg[n - 1].image.y;
      // 仅在末段明显触地后反弹（先向下 y 增大，再向上 y 减小）时取触地点 n-2
      if (b > a + 3.0 && c < b - 3.0) {
        return seg[n - 2];
      }
    }
    return seg.last;
  }

  /// 构建高空视差补偿后的 2D 球场飞行弧线（首尾精准锚定在起止球场点，中间保留横向曲率）。
  static List<Point2D> _buildCourtArc({
    required List<_BallSample> seg,
    required int startIdx,
    required int endIdx,
    required CourtMapper courtMapper,
    required Point2D startAnchor,
    required Point2D endAnchor,
  }) {
    if (endIdx <= startIdx) return [startAnchor, endAnchor];

    final rawStart =
        courtMapper.imageToCourt(seg[startIdx].image, roundTo2Decimals: false);
    final rawEnd =
        courtMapper.imageToCourt(seg[endIdx].image, roundTo2Decimals: false);
    final span = math.max(1, endIdx - startIdx);

    final pts = <Point2D>[];
    for (var i = startIdx; i <= endIdx; i++) {
      final t = (i - startIdx) / span;
      final linearX = startAnchor.x + (endAnchor.x - startAnchor.x) * t;
      final linearY = startAnchor.y + (endAnchor.y - startAnchor.y) * t;

      final rawCur =
          courtMapper.imageToCourt(seg[i].image, roundTo2Decimals: false);
      final rawLinX = rawStart.x + (rawEnd.x - rawStart.x) * t;
      // 保留横向弯曲残差（如劈吊/滑板折射），抑制单目高度导致的纵向偏移
      final lateralDelta = (rawCur.x - rawLinX).clamp(-0.9, 0.9);
      // 端点残差自然归零（sin(pi * t) 包络）
      final env = math.sin(math.pi * t);
      final x = _round2(
        (linearX + lateralDelta * env * 0.65)
            .clamp(-1.0, CourtConstants.courtWidth + 1.0),
      );
      final y = _round2(
        linearY.clamp(-1.0, CourtConstants.courtLength + 1.0),
      );
      pts.add(Point2D(x, y));
    }
    return pts;
  }

  static LandingPoint _makeLandingPoint({
    required _BallSample sample,
    required Point2D courtPos,
    required PlayerSide? fromHitter,
    required bool isTerminal,
  }) {
    final inDoubles = courtPos.x >= 0.0 &&
        courtPos.x <= CourtConstants.courtWidth &&
        courtPos.y >= 0.0 &&
        courtPos.y <= CourtConstants.courtLength;
    final inSingles = courtPos.x >= CourtConstants.singlesMargin &&
        courtPos.x <= CourtConstants.courtWidth - CourtConstants.singlesMargin &&
        courtPos.y >= 0.0 &&
        courtPos.y <= CourtConstants.courtLength;
    final targetHalf =
        courtPos.y < CourtConstants.netY ? PlayerSide.upper : PlayerSide.lower;

    return LandingPoint(
      frame: sample.frame,
      timeSec: sample.timeSec,
      rallyId: sample.rallyId,
      courtPosition: courtPos,
      imagePosition: sample.image,
      targetHalf: targetHalf,
      fromHitter: fromHitter,
      inDoublesCourt: inDoubles,
      inSinglesCourt: inSingles,
      isTerminalLanding: isTerminal,
    );
  }

  static double _estimateCourtPixelHeight(CourtMapper courtMapper) {
    final topL = courtMapper.courtToImage(const Point2D(0, 0));
    final topR =
        courtMapper.courtToImage(const Point2D(CourtConstants.courtWidth, 0));
    final botL =
        courtMapper.courtToImage(const Point2D(0, CourtConstants.courtLength));
    final botR = courtMapper.courtToImage(
      const Point2D(CourtConstants.courtWidth, CourtConstants.courtLength),
    );
    final topY = (topL.y + topR.y) * 0.5;
    final botY = (botL.y + botR.y) * 0.5;
    return math.max(180.0, (botY - topY).abs());
  }

  static Point2D _clampOutlierCourt(Point2D pt) {
    return Point2D(
      _round2(pt.x.clamp(-1.2, CourtConstants.courtWidth + 1.2)),
      _round2(pt.y.clamp(-1.2, CourtConstants.courtLength + 1.2)),
    );
  }

  static double _hypot(double a, double b) => math.sqrt(a * a + b * b);

  static double _round2(double v) => (v * 100.0).round() / 100.0;
}
