import 'dart:math' as math;

import '../../core/constants/court_constants.dart';
import '../models/detection_record.dart';
import '../models/point2d.dart';
import '../models/pose_models.dart';
import '../models/shot_analytics.dart';
import 'court_mapper.dart';
import 'monotrack_3d_solver.dart';
import 'stroke_biomechanics_analyzer.dart';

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

class _ClassifiedShot {
  const _ClassifiedShot({
    required this.type,
    required this.confidence,
    required this.isCrossCourt,
    required this.flightDurationSec,
    required this.courtDistanceM,
    required this.avgCourtSpeedMps,
    required this.arcRatio,
    this.serveZone,
    this.estimatedLaunchSpeedKmh,
    this.avgFlightSpeedKmh,
    this.speedConfidence = 0.0,
    this.trajectory3D,
  });

  final ShotType type;
  final double confidence;
  final bool isCrossCourt;
  final double flightDurationSec;
  final double courtDistanceM;
  final double avgCourtSpeedMps;
  final double arcRatio;
  final int? serveZone;
  final double? estimatedLaunchSpeedKmh;
  final double? avgFlightSpeedKmh;
  final double speedConfidence;
  final Trajectory3DProfile? trajectory3D;
}

/// v1.04 技战术击球点、落点九宫格、移动效率、球种分类与气动阻力球速分析引擎：
/// - 透视尺度归一化球员耦合 + 宏观出球飞行方向联合判方，消除单目高空球偏向「上场」的系统误差；
/// - 强化抛物线自然弧顶过滤 + 羽毛球严格交替击球去重，保证每回合双方拍数物理对称；
/// - 8 类球种软打分分类（发小球 1/2/3 号区、发后场 4/5 号区、高远、吊、杀、平抽挡、挑、网前）+ 直线/斜线判定；
/// - 逐拍路径距离积分、接球净位移、调动杠杆比、步法直达率与综合效率评分（0–100）。
class ShotAnalyticsEngine {
  ShotAnalyticsEngine._();

  /// 从逐帧检测记录与球场单应性映射计算完整击球、落点九宫格、移动效率、球种、3D轨迹与动作生物力学统计。
  static ShotAnalyticsSummary analyze({
    required List<DetectionRecord> records,
    required CourtMapper courtMapper,
    double fps = 30.0,
    double minHitIntervalSec = 0.22,
    int? imageWidth,
    int? imageHeight,
    Map<int, List<PlayerPose>>? posesByFrame,
  }) {
    if (records.isEmpty) return ShotAnalyticsSummary.empty;
    final safeFps = fps > 0 ? fps : 30.0;
    final courtPixelHeight = _estimateCourtPixelHeight(courtMapper);

    final corners = courtMapper.imageCorners.asList;
    var estW = 640.0;
    var estH = 480.0;
    for (final c in corners) {
      if (c.x * 1.25 > estW) estW = c.x * 1.25;
      if (c.y * 1.12 > estH) estH = c.y * 1.12;
    }
    final camera3D = MonocularCourtCamera.fromCourtMapper(
      courtMapper,
      imageWidth: (imageWidth != null && imageWidth > 16)
          ? imageWidth.toDouble()
          : estW,
      imageHeight: (imageHeight != null && imageHeight > 16)
          ? imageHeight.toDouble()
          : estH,
    );

    final segments = _extractContinuousBallSegments(
      records,
      safeFps: safeFps,
      maxGapSec: 0.85,
      maxInterpSteps: 3,
    );

    final allHits = <HitEvent>[];
    final allLandings = <LandingPoint>[];
    final allTrajectories = <ShuttleTrajectorySegment>[];
    final allMovementSamples = <ShotMovementSample>[];

    // 追踪已记录首拍发球的回合编号，避免同回合内 YOLO 断轨重连被重复计为发球
    final servedRallyIds = <int>{};
    double? lastSegmentEndTimeSec;

    for (final seg in segments) {
      if (seg.length < 3) continue;

      final segRallyId = seg.first.rallyId;
      final isNewRallyWindow = segRallyId != null
          ? !servedRallyIds.contains(segRallyId)
          : (lastSegmentEndTimeSec == null ||
              seg.first.timeSec - lastSegmentEndTimeSec >= 1.8);
      lastSegmentEndTimeSec = seg.last.timeSec;

      final rawHitsInSeg = _detectHitsInSegment(
        seg: seg,
        records: records,
        courtMapper: courtMapper,
        courtPixelHeight: courtPixelHeight,
        minHitIntervalSec: minHitIntervalSec,
      );

      // 强制羽毛球「上下场交替击球」去重，并在同侧长时间间隔时补回被漏检的对手折返拍
      final hitsInSeg = _enforceAlternatingHits(
        rawHitsInSeg,
        seg,
        courtPixelHeight: courtPixelHeight,
      );

      final hitSampleIndices = <int>[];
      final hitEventsInSeg = <HitEvent>[];
      final isServeFlags = <bool>[];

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

        hitSampleIndices.add(cand.sampleIdx);
        hitEventsInSeg.add(HitEvent(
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
        ));
        isServeFlags.add(false);
      }

      // 首拍入段起手拍/发球识别：不仅限于新回合首段，也覆盖断轨重连段入段首拍，消除漏拍
      if (hitEventsInSeg.isNotEmpty && hitSampleIndices.first >= 2) {
        final firstHit = hitEventsInSeg.first;
        final s0 = seg.first;
        final dt0 = seg[hitSampleIndices.first].timeSec - s0.timeSec;
        // 起手击球方必然与段内第一拐点接球方互为对手
        final starterSide = firstHit.hitter.opposite;
        final upper0 = _nearestPlayerCourt(records, s0.recordIdx, PlayerSide.upper);
        final lower0 = _nearestPlayerCourt(records, s0.recordIdx, PlayerSide.lower);
        final starterCourt =
            starterSide == PlayerSide.upper ? upper0 : lower0;
        final origin = _projectHitToCourt(
          ballImage: s0.image,
          courtMapper: courtMapper,
          hitterCourt: starterCourt,
        );
        final validFlight =
            origin.distanceTo(firstHit.hitCourtPosition) >= 1.8;

        if (dt0 >= 0.16 && validFlight) {
          final starterEvt = HitEvent(
            frame: s0.frame,
            timeSec: s0.timeSec,
            rallyId: s0.rallyId ?? firstHit.rallyId,
            hitter: starterSide,
            ballImage: s0.image,
            hitCourtPosition: origin,
            upperPlayerCourt: upper0,
            lowerPlayerCourt: lower0,
            outboundSpeedPxPerSec: _segmentInitialSpeedPxPerSec(seg, 0),
            directionChangeDeg: 0.0,
            confidence: isNewRallyWindow ? 0.85 : 0.72,
          );
          hitSampleIndices.insert(0, 0);
          hitEventsInSeg.insert(0, starterEvt);
          isServeFlags.insert(0, isNewRallyWindow);
          if (isNewRallyWindow && segRallyId != null) {
            servedRallyIds.add(segRallyId);
          }
        } else if (isNewRallyWindow) {
          isServeFlags[0] = true;
          if (segRallyId != null) servedRallyIds.add(segRallyId);
        }
      } else if (isNewRallyWindow && hitEventsInSeg.isNotEmpty) {
        isServeFlags[0] = true;
        if (segRallyId != null) servedRallyIds.add(segRallyId);
      }

      allHits.addAll(hitEventsInSeg);

      // 无显式拐点段：仅当该片段真实跨网飞行时才计入轨迹与落点，并严格按飞行方向推断击球方
      if (hitEventsInSeg.isEmpty) {
        final terminalSample = _findTerminalLandingSample(seg, startIdx: 0);
        final termIdx = seg.indexOf(terminalSample);
        if (termIdx < 3) continue;

        final flightDy = terminalSample.image.y - seg.first.image.y;
        final rawStartCourt = _clampOutlierCourt(
          courtMapper.imageToCourt(seg.first.image, roundTo2Decimals: true),
        );
        final landCourt = _clampOutlierCourt(
          courtMapper.imageToCourt(terminalSample.image, roundTo2Decimals: true),
        );

        // 过滤非跨网的空中短噪点残段（防止 YOLO 丢球重连产生大量假上场球）
        final spansEnoughImageY = flightDy.abs() >= courtPixelHeight * 0.18;
        final crossesCourtNet =
            (rawStartCourt.y - CourtConstants.netY) *
                    (landCourt.y - CourtConstants.netY) <
                0;
        if (!spansEnoughImageY && !crossesCourtNet) {
          continue;
        }

        // 依据飞行方向推断击球方（向画面下方/下半场飞 = 上场击出；向画面上方/上半场飞 = 下场击出）
        final inferredHitter =
            flightDy >= 0 ? PlayerSide.upper : PlayerSide.lower;
        final upper0 = _nearestPlayerCourt(records, seg.first.recordIdx, PlayerSide.upper);
        final lower0 = _nearestPlayerCourt(records, seg.first.recordIdx, PlayerSide.lower);
        final startCourt = _projectHitToCourt(
          ballImage: seg.first.image,
          courtMapper: courtMapper,
          hitterCourt: inferredHitter == PlayerSide.upper ? upper0 : lower0,
        );

        final cls = _classifySegmentShot(
          seg: seg,
          startIdx: 0,
          endIdx: termIdx,
          startCourt: startCourt,
          endCourt: landCourt,
          hitter: inferredHitter,
          courtMapper: courtMapper,
          camera3D: camera3D,
          courtPixelHeight: courtPixelHeight,
          isFirstShotInRally: isNewRallyWindow,
          isTerminal: true,
        );
        if (isNewRallyWindow && segRallyId != null) {
          servedRallyIds.add(segRallyId);
        }

        final trajPts = _buildCourtArc(
          seg: seg,
          startIdx: 0,
          endIdx: termIdx,
          courtMapper: courtMapper,
          startAnchor: startCourt,
          endAnchor: landCourt,
        );
        allTrajectories.add(ShuttleTrajectorySegment(
          rallyId: terminalSample.rallyId,
          startFrame: seg.first.frame,
          endFrame: terminalSample.frame,
          hitter: inferredHitter,
          courtPoints: trajPts,
          landingPoint: landCourt,
          isTerminal: true,
          shotType: cls.type,
          serveZone: cls.serveZone,
          isCrossCourt: cls.isCrossCourt,
          flightDurationSec: cls.flightDurationSec,
          courtDistanceM: cls.courtDistanceM,
          avgCourtSpeedMps: cls.avgCourtSpeedMps,
          arcRatio: cls.arcRatio,
          shotConfidence: cls.confidence,
          estimatedLaunchSpeedKmh: cls.estimatedLaunchSpeedKmh,
          avgFlightSpeedKmh: cls.avgFlightSpeedKmh,
          speedConfidence: cls.speedConfidence,
          trajectory3D: cls.trajectory3D,
        ));
        allLandings.add(_makeLandingPoint(
          sample: terminalSample,
          courtPos: landCourt,
          fromHitter: inferredHitter,
          isTerminal: true,
        ));
        continue;
      }

      // 记录每拍落点质量（供后续移动效率计算关联）
      final placementQualityByHitIdx =
          List<double>.filled(hitEventsInSeg.length, 0.55);

      // 连续两拍之间：严格要求 curHit.hitter != nextHit.hitter 才计为有效球种与落区
      for (var k = 0; k < hitEventsInSeg.length - 1; k++) {
        final sIdx = hitSampleIndices[k];
        final eIdx = hitSampleIndices[k + 1];
        final curHit = hitEventsInSeg[k];
        final nextHit = hitEventsInSeg[k + 1];
        if (nextHit.hitter == curHit.hitter) continue;

        final cls = _classifySegmentShot(
          seg: seg,
          startIdx: sIdx,
          endIdx: eIdx,
          startCourt: curHit.hitCourtPosition,
          endCourt: nextHit.hitCourtPosition,
          hitter: curHit.hitter,
          courtMapper: courtMapper,
          camera3D: camera3D,
          courtPixelHeight: courtPixelHeight,
          isFirstShotInRally: isServeFlags[k],
          isTerminal: false,
        );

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
          shotType: cls.type,
          serveZone: cls.serveZone,
          isCrossCourt: cls.isCrossCourt,
          flightDurationSec: cls.flightDurationSec,
          courtDistanceM: cls.courtDistanceM,
          avgCourtSpeedMps: cls.avgCourtSpeedMps,
          arcRatio: cls.arcRatio,
          shotConfidence: cls.confidence,
          estimatedLaunchSpeedKmh: cls.estimatedLaunchSpeedKmh,
          avgFlightSpeedKmh: cls.avgFlightSpeedKmh,
          speedConfidence: cls.speedConfidence,
          trajectory3D: cls.trajectory3D,
        ));

        final lp = _makeLandingPoint(
          sample: seg[eIdx],
          courtPos: nextHit.hitCourtPosition,
          fromHitter: curHit.hitter,
          isTerminal: false,
        );
        allLandings.add(lp);
        placementQualityByHitIdx[k] = _computePlacementQuality(lp);
      }

      // 最后一拍之后到轨迹结束 -> 回合末端落点（仅当球确实朝对手方向飞出 >= 2.2m 时计入终结拍）
      final lastIdx = hitSampleIndices.last;
      final lastHit = hitEventsInSeg.last;
      if (seg.length - 1 - lastIdx >= 2) {
        final terminalSample =
            _findTerminalLandingSample(seg, startIdx: lastIdx);
        final termIdx = seg.indexOf(terminalSample);
        final landCourt = _clampOutlierCourt(
          courtMapper.imageToCourt(terminalSample.image, roundTo2Decimals: true),
        );
        final flightDistM = lastHit.hitCourtPosition.distanceTo(landCourt);
        if (flightDistM >= 1.25) {
          final cls = _classifySegmentShot(
            seg: seg,
            startIdx: lastIdx,
            endIdx: termIdx,
            startCourt: lastHit.hitCourtPosition,
            endCourt: landCourt,
            hitter: lastHit.hitter,
            courtMapper: courtMapper,
            camera3D: camera3D,
            courtPixelHeight: courtPixelHeight,
            isFirstShotInRally: isServeFlags.last,
            isTerminal: true,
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
            shotType: cls.type,
            serveZone: cls.serveZone,
            isCrossCourt: cls.isCrossCourt,
            flightDurationSec: cls.flightDurationSec,
            courtDistanceM: cls.courtDistanceM,
            avgCourtSpeedMps: cls.avgCourtSpeedMps,
            arcRatio: cls.arcRatio,
            shotConfidence: cls.confidence,
            estimatedLaunchSpeedKmh: cls.estimatedLaunchSpeedKmh,
            avgFlightSpeedKmh: cls.avgFlightSpeedKmh,
            speedConfidence: cls.speedConfidence,
            trajectory3D: cls.trajectory3D,
          ));
          final lp = _makeLandingPoint(
            sample: terminalSample,
            courtPos: landCourt,
            fromHitter: lastHit.hitter,
            isTerminal: true,
          );
          allLandings.add(lp);
          placementQualityByHitIdx[hitEventsInSeg.length - 1] =
              _computePlacementQuality(lp);
        }
      }

      // 3. 计算该连续回合内每一拍的移动距离与移动击球效率采样
      allMovementSamples.addAll(_computeMovementSamplesInSegment(
        seg: seg,
        records: records,
        hitSampleIndices: hitSampleIndices,
        hitEvents: hitEventsInSeg,
        placementQualities: placementQualityByHitIdx,
        safeFps: safeFps,
      ));
    }

    final biomechanics = StrokeBiomechanicsAnalyzer.analyzeAll(
      hitEvents: allHits,
      trajectories: allTrajectories,
      records: records,
      posesByFrame: posesByFrame,
      fps: safeFps,
    );

    return ShotAnalyticsSummary.fromParts(
      hitEvents: allHits,
      landingPoints: allLandings,
      trajectories: allTrajectories,
      movementSamples: allMovementSamples,
      biomechanicsSamples: biomechanics,
    );
  }

  /// 强制同回合交替击球：
  /// 1. 若同侧相邻候选间隔 < 0.48s，属于同一次击球抖动重检，合并保留高分者；
  /// 2. 若间隔 >= 0.48s 且中间有 >= 4 个采样，说明中间漏检了一拍对手回球，
  ///    在两拍之间搜索物理往返极值拐点并补回对手击球，彻底消除同侧漏拍。
  static List<_HitCandidate> _enforceAlternatingHits(
    List<_HitCandidate> sorted,
    List<_BallSample> seg, {
    double courtPixelHeight = 320.0,
  }) {
    if (sorted.length <= 1) return sorted;
    final result = <_HitCandidate>[sorted.first];
    for (var i = 1; i < sorted.length; i++) {
      final cur = sorted[i];
      final prev = result.last;
      if (cur.hitter != prev.hitter) {
        result.add(cur);
        continue;
      }

      final prevSample = seg[prev.sampleIdx];
      final curSample = seg[cur.sampleIdx];
      final dtBetween = curSample.timeSec - prevSample.timeSec;

      if (dtBetween >= 0.48 && cur.sampleIdx - prev.sampleIdx >= 4) {
        // 搜索对手回球的最大折返极值：上场刚击完球向下飞，对手回球拐点应靠近画面最下沿（max y）；
        // 下场刚击完球向上飞，对手回球拐点应靠近画面最上沿（min y）。
        var bestIdx = -1;
        var bestExtremeY = prev.hitter == PlayerSide.upper
            ? double.negativeInfinity
            : double.infinity;
        for (var j = prev.sampleIdx + 2; j <= cur.sampleIdx - 2; j++) {
          final y = seg[j].image.y;
          if (prev.hitter == PlayerSide.upper) {
            if (y > bestExtremeY) {
              bestExtremeY = y;
              bestIdx = j;
            }
          } else {
            if (y < bestExtremeY) {
              bestExtremeY = y;
              bestIdx = j;
            }
          }
        }

        if (bestIdx > prev.sampleIdx && bestIdx < cur.sampleIdx) {
          final mid = seg[bestIdx];
          final dt1 = mid.timeSec - prevSample.timeSec;
          final dt2 = curSample.timeSec - mid.timeSec;
          final dy1 = (mid.image.y - prevSample.image.y).abs();
          final dy2 = (curSample.image.y - mid.image.y).abs();
          if (dt1 >= 0.16 &&
              dt2 >= 0.16 &&
              math.min(dy1, dy2) >= courtPixelHeight * 0.10) {
            final nextRef = seg[math.min(bestIdx + 1, seg.length - 1)];
            final prevRef = seg[math.max(0, bestIdx - 1)];
            final dtOut = math.max(0.016, nextRef.timeSec - mid.timeSec);
            final vxOut = (nextRef.image.x - mid.image.x) / dtOut;
            final vyOut = (nextRef.image.y - mid.image.y) / dtOut;
            final outSpeed = _hypot(vxOut, vyOut);

            final dtIn = math.max(0.016, mid.timeSec - prevRef.timeSec);
            final vxIn = (mid.image.x - prevRef.image.x) / dtIn;
            final vyIn = (mid.image.y - prevRef.image.y) / dtIn;
            final inSpeed = _hypot(vxIn, vyIn);
            var angleDeg = 90.0;
            if (inSpeed > 1e-3 && outSpeed > 1e-3) {
              final cosT = ((vxIn * vxOut + vyIn * vyOut) / (inSpeed * outSpeed))
                  .clamp(-1.0, 1.0);
              angleDeg = math.acos(cosT) * 180.0 / math.pi;
            }

            result.add(_HitCandidate(
              sampleIdx: bestIdx,
              score: 0.60,
              hitter: prev.hitter.opposite,
              outboundSpeed: outSpeed,
              angleDeg: angleDeg,
            ));
            result.add(cur);
            continue;
          }
        }
      }

      // 同一半场短间隔连续重复候选 -> 保留置信度更高的那一帧
      if (cur.score > prev.score) {
        result[result.length - 1] = cur;
      }
    }
    return result;
  }

  /// v1.03 公开发球 1~5 号区判定接口（基于目标半场发球框内距网纵深与距中线横向偏移）：
  /// - 1 号区：网前内角（T 字区）
  /// - 2 号区：网前中路
  /// - 3 号区：网前外角（近边线）
  /// - 4 号区：后场外角（近边线偷袭）
  /// - 5 号区：后场内角（近中线偷袭）
  static int classifyServeZone(Point2D landingCourt) {
    final depthFromNet = (landingCourt.y - CourtConstants.netY).abs();
    final lateralFromMid = (landingCourt.x - CourtConstants.courtWidth / 2.0).abs();

    if (depthFromNet < 3.60) {
      if (lateralFromMid < 1.05) return 1;
      if (lateralFromMid < 2.05) return 2;
      return 3;
    } else {
      if (lateralFromMid < 1.50) return 5;
      return 4;
    }
  }

  /// v1.03 公开球种多特征软打分分类接口（同时支持离线分析与单元测试验证）。
  static ({ShotType type, int? serveZone, bool isCrossCourt, double confidence})
      classifyShot({
    required Point2D startCourt,
    required Point2D endCourt,
    required double flightDurationSec,
    required double arcRatio,
    required bool isFirstShotInRally,
    int sampleCount = 10,
  }) {
    const netY = CourtConstants.netY;
    final dStart = (startCourt.y - netY).abs();
    final dEnd = (endCourt.y - netY).abs();
    final courtDist = startCourt.distanceTo(endCourt);
    final dt = math.max(0.08, flightDurationSec);
    final avgSpeed = courtDist / dt;
    final isCross = (endCourt.x - startCourt.x).abs() >= 2.20;

    if (isFirstShotInRally && dStart >= 1.5 && dStart <= 5.5) {
      final zone = classifyServeZone(endCourt);
      final isShort = zone <= 3;
      return (
        type: isShort ? ShotType.serveShort : ShotType.serveDeep,
        serveZone: zone,
        isCrossCourt: isCross,
        confidence: 0.90,
      );
    }

    final arcWeight = sampleCount >= 6 ? 1.0 : 0.45;

    final scores = <ShotType, double>{
      ShotType.smash: _scoreSmash(dStart, dEnd, avgSpeed, arcRatio, dt, arcWeight),
      ShotType.clear: _scoreClear(dStart, dEnd, avgSpeed, arcRatio, dt, arcWeight),
      ShotType.drop: _scoreDrop(dStart, dEnd, avgSpeed, arcRatio, dt, arcWeight),
      ShotType.drive: _scoreDrive(dStart, dEnd, avgSpeed, arcRatio, dt, arcWeight),
      ShotType.lift: _scoreLift(dStart, dEnd, avgSpeed, arcRatio, dt, arcWeight),
      ShotType.netShot: _scoreNetShot(dStart, dEnd, courtDist, avgSpeed),
    };

    var bestType = ShotType.clear;
    var bestScore = -1.0;
    var secondScore = 0.0;
    for (final entry in scores.entries) {
      if (entry.value > bestScore) {
        secondScore = bestScore;
        bestScore = entry.value;
        bestType = entry.key;
      } else if (entry.value > secondScore) {
        secondScore = entry.value;
      }
    }

    final margin = (bestScore - math.max(0.0, secondScore)).clamp(0.0, 1.0);
    final conf = (0.45 + bestScore * 0.35 + margin * 0.25).clamp(0.35, 0.98);

    return (
      type: bestType,
      serveZone: null,
      isCrossCourt: isCross,
      confidence: conf,
    );
  }

  static double _ramp(double val, double low, double high) {
    if (high <= low) return val >= high ? 1.0 : 0.0;
    return ((val - low) / (high - low)).clamp(0.0, 1.0);
  }

  static double _invRamp(double val, double low, double high) =>
      1.0 - _ramp(val, low, high);

  static double _scoreSmash(
    double dStart,
    double dEnd,
    double avgSpeed,
    double arcRatio,
    double dt,
    double arcW,
  ) {
    final sStart = _ramp(dStart, 2.5, 4.2);
    final sEnd = _ramp(dEnd, 1.8, 3.2) * _invRamp(dEnd, 5.8, 7.2);
    final sSpeed = _ramp(avgSpeed, 9.5, 14.5);
    final sArc = _invRamp(arcRatio, 0.08, 0.19);
    final sTime = _invRamp(dt, 0.45, 0.85);
    return (sStart * 0.26 +
            sEnd * 0.14 +
            sSpeed * 0.34 +
            sTime * 0.14 +
            sArc * 0.12 * arcW) /
        (0.88 + 0.12 * arcW);
  }

  static double _scoreClear(
    double dStart,
    double dEnd,
    double avgSpeed,
    double arcRatio,
    double dt,
    double arcW,
  ) {
    final sStart = _ramp(dStart, 2.8, 4.4);
    final sEnd = _ramp(dEnd, 4.0, 5.3);
    final sArc = _ramp(arcRatio, 0.11, 0.24);
    final sTime = _ramp(dt, 0.72, 1.15);
    final sSpeed = _invRamp(avgSpeed, 10.5, 15.0);
    return (sStart * 0.24 +
            sEnd * 0.30 +
            sTime * 0.20 +
            sSpeed * 0.08 +
            sArc * 0.18 * arcW) /
        (0.82 + 0.18 * arcW);
  }

  static double _scoreDrop(
    double dStart,
    double dEnd,
    double avgSpeed,
    double arcRatio,
    double dt,
    double arcW,
  ) {
    final sStart = _ramp(dStart, 2.8, 4.5);
    final sEnd = _invRamp(dEnd, 2.1, 3.3);
    final sSpeed = _invRamp(avgSpeed, 8.5, 13.0);
    final sArc = _invRamp(arcRatio, 0.16, 0.30);
    return (sStart * 0.32 + sEnd * 0.38 + sSpeed * 0.20 + sArc * 0.10 * arcW) /
        (0.90 + 0.10 * arcW);
  }

  static double _scoreDrive(
    double dStart,
    double dEnd,
    double avgSpeed,
    double arcRatio,
    double dt,
    double arcW,
  ) {
    final sStartMid = _ramp(dStart, 1.5, 2.4) * _invRamp(dStart, 4.3, 5.6);
    final sEnd = _ramp(dEnd, 2.0, 3.4);
    final sSpeed = _ramp(avgSpeed, 8.8, 13.5);
    final sArc = _invRamp(arcRatio, 0.05, 0.13);
    final sTime = _invRamp(dt, 0.40, 0.72);
    return (sStartMid * 0.28 +
            sEnd * 0.16 +
            sSpeed * 0.26 +
            sTime * 0.14 +
            sArc * 0.16 * arcW) /
        (0.84 + 0.16 * arcW);
  }

  static double _scoreLift(
    double dStart,
    double dEnd,
    double avgSpeed,
    double arcRatio,
    double dt,
    double arcW,
  ) {
    final sStartFront = _invRamp(dStart, 2.1, 3.2);
    final sEndBack = _ramp(dEnd, 3.8, 5.2);
    final sArc = _ramp(arcRatio, 0.10, 0.22);
    final sTime = _ramp(dt, 0.68, 1.10);
    return (sStartFront * 0.34 +
            sEndBack * 0.34 +
            sTime * 0.16 +
            sArc * 0.16 * arcW) /
        (0.84 + 0.16 * arcW);
  }

  static double _scoreNetShot(
    double dStart,
    double dEnd,
    double courtDist,
    double avgSpeed,
  ) {
    final sStartFront = _invRamp(dStart, 2.0, 3.1);
    final sEndFront = _invRamp(dEnd, 2.0, 3.1);
    final sDist = _invRamp(courtDist, 3.5, 5.4);
    final sSpeed = _invRamp(avgSpeed, 6.5, 10.5);
    return sStartFront * 0.34 +
        sEndFront * 0.34 +
        sDist * 0.20 +
        sSpeed * 0.12;
  }

  /// v1.04 公开发球/击球离拍初速与全程飞行均速物理估计接口（二次空气阻力反演 + 初段透视速度自适应融合）。
  static ({double? launchKmh, double? avgFlightKmh, double confidence})
      estimateShotSpeed({
    required double courtDistanceM,
    required double flightDurationSec,
    required double arcRatio,
    required ShotType shotType,
    bool isTerminal = false,
    double? earlyWindowSpeedMps,
    int sampleCount = 10,
  }) {
    if (courtDistanceM < 1.1 || flightDurationSec < 0.09) {
      return (launchKmh: null, avgFlightKmh: null, confidence: 0.0);
    }

    const featherDragLengthM = 4.6;
    const highArcEffectiveDragLengthM = 6.2;

    final dt = flightDurationSec;
    final dHoriz = courtDistanceM;

    // 1. 估算 3D 有效飞行路径长度 s3d
    final double s3d;
    if (shotType == ShotType.smash ||
        shotType == ShotType.drive ||
        shotType == ShotType.netShot ||
        shotType == ShotType.serveShort) {
      final double dz = shotType == ShotType.smash
          ? (isTerminal ? 2.1 : 1.6)
          : 0.4;
      s3d = math.sqrt(dHoriz * dHoriz + dz * dz);
    } else {
      final dzApex = (arcRatio * 16.0).clamp(0.6, 5.8);
      final ratio = (2.0 * dzApex) / math.max(1.5, dHoriz);
      s3d = dHoriz * math.sqrt(1.0 + ratio * ratio);
    }

    // 2. 主路径 A：整拍二次空气阻力反演 v0 = L * (exp(s / L) - 1) / dt
    final isHighArcType = shotType == ShotType.clear ||
        shotType == ShotType.lift ||
        shotType == ShotType.serveDeep;
    final effectiveL =
        isHighArcType ? highArcEffectiveDragLengthM : featherDragLengthM;
    final clampedRatio = (s3d / effectiveL).clamp(0.05, 2.35);
    final v0DragMps = (effectiveL * (math.exp(clampedRatio) - 1.0)) / dt;

    // 3. 辅助路径 B：出球初段局部透视速度 + 半窗阻力回推
    double v0Mps = v0DragMps;
    double conf = dHoriz < 2.0
        ? 0.52
        : (sampleCount >= 6 ? 0.72 : 0.58);

    if (earlyWindowSpeedMps != null &&
        earlyWindowSpeedMps > 2.0 &&
        sampleCount >= 6) {
      final sWinApprox = (earlyWindowSpeedMps * 0.08).clamp(0.2, 3.0);
      final v0LocalMps =
          earlyWindowSpeedMps * math.exp(sWinApprox / (2.0 * featherDragLengthM));
      if (v0LocalMps >= 0.45 * v0DragMps && v0LocalMps <= 2.0 * v0DragMps) {
        v0Mps = 0.65 * v0DragMps + 0.35 * v0LocalMps;
        conf = 0.85;
      }
    }

    final maxTypeKmh = switch (shotType) {
      ShotType.netShot => 150.0,
      ShotType.serveShort => 160.0,
      ShotType.drop => 230.0,
      ShotType.clear || ShotType.lift || ShotType.serveDeep => 320.0,
      ShotType.drive => 340.0,
      ShotType.smash => 380.0,
    };

    final launchKmh = (v0Mps * 3.6).clamp(20.0, maxTypeKmh);
    final avgFlightKmh = ((s3d / dt) * 3.6).clamp(15.0, 220.0);

    return (
      launchKmh: double.parse(launchKmh.toStringAsFixed(1)),
      avgFlightKmh: double.parse(avgFlightKmh.toStringAsFixed(1)),
      confidence: conf,
    );
  }

  static _ClassifiedShot _classifySegmentShot({
    required List<_BallSample> seg,
    required int startIdx,
    required int endIdx,
    required Point2D startCourt,
    required Point2D endCourt,
    required PlayerSide hitter,
    required CourtMapper courtMapper,
    required MonocularCourtCamera camera3D,
    required double courtPixelHeight,
    required bool isFirstShotInRally,
    required bool isTerminal,
  }) {
    final dt = math.max(0.08, seg[endIdx].timeSec - seg[startIdx].timeSec);
    final courtDist = startCourt.distanceTo(endCourt);
    final avgSpeed = courtDist / dt;

    final pStart = seg[startIdx].image;
    final pEnd = seg[endIdx].image;
    final span = math.max(1, endIdx - startIdx);
    var maxLiftPx = 0.0;
    for (var i = startIdx + 1; i < endIdx; i++) {
      final t = (i - startIdx) / span;
      final lineY = pStart.y + (pEnd.y - pStart.y) * t;
      final lift = lineY - seg[i].image.y;
      if (lift > maxLiftPx) maxLiftPx = lift;
    }
    final arcRatio =
        (maxLiftPx / math.max(120.0, courtPixelHeight)).clamp(0.0, 1.5);

    final res = classifyShot(
      startCourt: startCourt,
      endCourt: endCourt,
      flightDurationSec: dt,
      arcRatio: arcRatio,
      isFirstShotInRally: isFirstShotInRally,
      sampleCount: endIdx - startIdx + 1,
    );

    // 计算出球初段 2~3 非插值帧局部透视速度（Path B）
    final earlySpeedMps = _computeEarlyWindowLocalSpeedMps(
      seg: seg,
      startIdx: startIdx,
      endIdx: endIdx,
      startCourtY: startCourt.y,
      courtMapper: courtMapper,
    );
    final speedRes = estimateShotSpeed(
      courtDistanceM: courtDist,
      flightDurationSec: dt,
      arcRatio: arcRatio,
      shotType: res.type,
      isTerminal: isTerminal,
      earlyWindowSpeedMps: earlySpeedMps,
      sampleCount: endIdx - startIdx + 1,
    );

    // v1.05 MonoTrack 3D 物理飞行重构与 3D 离拍合速度自适应融合
    final obs = <({double timeSec, Point2D image})>[];
    for (var i = startIdx; i <= endIdx; i++) {
      if (!seg[i].interpolated || i == startIdx || i == endIdx) {
        obs.add((timeSec: seg[i].timeSec, image: seg[i].image));
      }
    }
    final traj3D = MonoTrack3DSolver.solveShot(
      camera: camera3D,
      observations: obs,
      startCourt: startCourt,
      endCourt: endCourt,
      shotType: res.type,
      isTerminal: isTerminal,
      courtPixelHeight: courtPixelHeight,
    );

    var fusedLaunchKmh = speedRes.launchKmh;
    var fusedConf = speedRes.confidence;
    if (traj3D != null &&
        fusedLaunchKmh != null &&
        traj3D.reprojectionErrorPx <= courtPixelHeight * 0.09) {
      final l3d = traj3D.launchSpeed3DKmh;
      if (l3d >= fusedLaunchKmh * 0.55 && l3d <= fusedLaunchKmh * 1.85) {
        final maxTypeKmh = switch (res.type) {
          ShotType.netShot => 150.0,
          ShotType.serveShort => 160.0,
          ShotType.drop => 230.0,
          ShotType.clear || ShotType.lift || ShotType.serveDeep => 320.0,
          ShotType.drive => 340.0,
          ShotType.smash => 380.0,
        };
        fusedLaunchKmh = double.parse(
          (0.60 * l3d + 0.40 * fusedLaunchKmh)
              .clamp(20.0, maxTypeKmh)
              .toStringAsFixed(1),
        );
        fusedConf = math.max(fusedConf, 0.90);
      }
    }

    return _ClassifiedShot(
      type: res.type,
      serveZone: res.serveZone,
      confidence: res.confidence,
      isCrossCourt: res.isCrossCourt,
      flightDurationSec: dt,
      courtDistanceM: courtDist,
      avgCourtSpeedMps: avgSpeed,
      arcRatio: arcRatio,
      estimatedLaunchSpeedKmh: fusedLaunchKmh,
      avgFlightSpeedKmh: speedRes.avgFlightKmh,
      speedConfidence: fusedConf,
      trajectory3D: traj3D,
    );
  }

  /// 基于出球方所在深度行局部米/像素比计算初段 0.05–0.16s 瞬时推进速度（Path B）。
  static double? _computeEarlyWindowLocalSpeedMps({
    required List<_BallSample> seg,
    required int startIdx,
    required int endIdx,
    required double startCourtY,
    required CourtMapper courtMapper,
  }) {
    if (endIdx - startIdx < 3) return null;
    final rowY = startCourtY.clamp(0.5, CourtConstants.courtLength - 0.5);
    final leftImg = courtMapper.courtToImage(Point2D(0.0, rowY));
    final rightImg =
        courtMapper.courtToImage(Point2D(CourtConstants.courtWidth, rowY));
    final rowWidthPx = leftImg.distanceTo(rightImg);
    if (rowWidthPx < 40.0) return null;
    final meterPerPixel = CourtConstants.courtWidth / rowWidthPx;

    final t0 = seg[startIdx].timeSec;
    int? targetIdx;
    for (var i = startIdx + 2; i <= math.min(endIdx, startIdx + 4); i++) {
      if (seg[i].interpolated) continue;
      final dtWin = seg[i].timeSec - t0;
      if (dtWin >= 0.05 && dtWin <= 0.18) {
        targetIdx = i;
        break;
      }
    }
    if (targetIdx == null) return null;
    final dtWin = seg[targetIdx].timeSec - t0;
    if (dtWin <= 1e-4) return null;
    final dispPx = seg[startIdx].image.distanceTo(seg[targetIdx].image);
    return (dispPx * meterPerPixel) / dtWin;
  }

  static List<ShotMovementSample> _computeMovementSamplesInSegment({
    required List<_BallSample> seg,
    required List<DetectionRecord> records,
    required List<int> hitSampleIndices,
    required List<HitEvent> hitEvents,
    required List<double> placementQualities,
    required double safeFps,
  }) {
    final samples = <ShotMovementSample>[];
    final lastHitRecordBySide = <PlayerSide, int>{};

    final selfPaths = List<double>.filled(hitEvents.length, 0.0);
    final reactDisps = List<double>.filled(hitEvents.length, 0.0);
    final reactPaths = List<double>.filled(hitEvents.length, 0.0);
    final arrivalSpeeds = List<double>.filled(hitEvents.length, 0.0);

    for (var k = 0; k < hitEvents.length; k++) {
      final evt = hitEvents[k];
      final hitRecIdx = seg[hitSampleIndices[k]].recordIdx;
      final side = evt.hitter;

      final prevSameRecIdx = lastHitRecordBySide[side];
      if (prevSameRecIdx != null && hitRecIdx > prevSameRecIdx) {
        selfPaths[k] = _integratePlayerPathDistance(
          records,
          prevSameRecIdx,
          hitRecIdx,
          side,
          safeFps,
        );
      } else if (k > 0) {
        final prevRecIdx = seg[hitSampleIndices[k - 1]].recordIdx;
        selfPaths[k] = _integratePlayerPathDistance(
          records,
          prevRecIdx,
          hitRecIdx,
          side,
          safeFps,
        );
      }

      if (k > 0 && hitEvents[k - 1].hitter != side) {
        final oppHitRecIdx = seg[hitSampleIndices[k - 1]].recordIdx;
        final posAtOppHit = _nearestPlayerCourt(records, oppHitRecIdx, side);
        final posAtMyHit = _nearestPlayerCourt(records, hitRecIdx, side);
        if (posAtOppHit != null && posAtMyHit != null) {
          reactDisps[k] = posAtOppHit.distanceTo(posAtMyHit);
        }
        reactPaths[k] = _integratePlayerPathDistance(
          records,
          oppHitRecIdx,
          hitRecIdx,
          side,
          safeFps,
        );
        if (selfPaths[k] < reactPaths[k]) {
          selfPaths[k] = reactPaths[k];
        }
      }

      arrivalSpeeds[k] =
          _estimateInstantSpeedMps(records, hitRecIdx, side, safeFps);
      lastHitRecordBySide[side] = hitRecIdx;
    }

    for (var k = 0; k < hitEvents.length; k++) {
      final evt = hitEvents[k];
      var forcedOpp = 0.0;
      if (k + 1 < hitEvents.length && hitEvents[k + 1].hitter != evt.hitter) {
        forcedOpp = reactPaths[k + 1] > 0.05
            ? reactPaths[k + 1]
            : reactDisps[k + 1];
      }

      samples.add(ShotMovementSample(
        frame: evt.frame,
        rallyId: evt.rallyId,
        hitter: evt.hitter,
        selfPathDistanceM: selfPaths[k],
        reactDisplacementM: reactDisps[k],
        reactPathDistanceM: reactPaths[k],
        forcedOpponentDistanceM: forcedOpp,
        arrivalSpeedMps: arrivalSpeeds[k],
        placementQuality: placementQualities[k],
      ));
    }

    return samples;
  }

  static double _integratePlayerPathDistance(
    List<DetectionRecord> records,
    int startRecIdx,
    int endRecIdx,
    PlayerSide side,
    double safeFps,
  ) {
    if (endRecIdx <= startRecIdx) return 0.0;
    final s = startRecIdx.clamp(0, records.length - 1);
    final e = endRecIdx.clamp(0, records.length - 1);
    Point2D? prevPt;
    double? prevTime;
    var total = 0.0;

    for (var i = s; i <= e; i++) {
      final rec = records[i];
      final pt = side == PlayerSide.upper
          ? rec.upperPlayer.court
          : rec.lowerPlayer.court;
      if (pt == null) continue;
      final t = rec.timeSec ?? (rec.frame / safeFps);

      if (prevPt != null && prevTime != null) {
        final dt = math.max(1.0 / safeFps, t - prevTime);
        final dist = prevPt.distanceTo(pt);
        final maxPossible = CourtConstants.maxHumanSpeed * dt * 1.25;
        if (dist >= CourtConstants.minMovementThreshold && dist <= maxPossible) {
          total += dist;
        }
      }
      prevPt = pt;
      prevTime = t;
    }
    return total;
  }

  static double _estimateInstantSpeedMps(
    List<DetectionRecord> records,
    int centerIdx,
    PlayerSide side,
    double safeFps,
  ) {
    final rec = records[centerIdx];
    final recordedSpeed =
        side == PlayerSide.upper ? rec.upperPlayer.speed : rec.lowerPlayer.speed;
    if (recordedSpeed != null && recordedSpeed > 0) {
      return recordedSpeed.clamp(0.0, CourtConstants.maxHumanSpeed);
    }
    final prevIdx = math.max(0, centerIdx - 2);
    final nextIdx = math.min(records.length - 1, centerIdx + 2);
    final p1 = _nearestPlayerCourt(records, prevIdx, side);
    final p2 = _nearestPlayerCourt(records, nextIdx, side);
    if (p1 == null || p2 == null || nextIdx == prevIdx) return 0.0;
    final t1 = records[prevIdx].timeSec ?? (records[prevIdx].frame / safeFps);
    final t2 = records[nextIdx].timeSec ?? (records[nextIdx].frame / safeFps);
    final dt = (t2 - t1).abs();
    if (dt < 1e-3) return 0.0;
    return (p1.distanceTo(p2) / dt).clamp(0.0, CourtConstants.maxHumanSpeed);
  }

  static double _computePlacementQuality(LandingPoint lp) {
    if (!lp.inDoublesCourt) return 0.15;
    final centerY = lp.targetHalf == PlayerSide.upper
        ? CourtConstants.netY * 0.5
        : CourtConstants.netY * 1.5;
    final center = Point2D(CourtConstants.courtWidth * 0.5, centerY);
    final distFromCenter = lp.courtPosition.distanceTo(center);
    return (0.25 + (distFromCenter / 4.2) * 0.75).clamp(0.25, 1.0);
  }

  static double _segmentInitialSpeedPxPerSec(List<_BallSample> seg, int startIdx) {
    if (startIdx + 2 >= seg.length) return 0.0;
    final dt = seg[startIdx + 2].timeSec - seg[startIdx].timeSec;
    if (dt <= 1e-4) return 0.0;
    return seg[startIdx].image.distanceTo(seg[startIdx + 2].image) / dt;
  }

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

  /// 在单个连续轨迹段中检测击球瞬间（透视尺度归一化距离 + 宏观出球飞行方向 + 严苛自然弧顶抑制）。
  static List<_HitCandidate> _detectHitsInSegment({
    required List<_BallSample> seg,
    required List<DetectionRecord> records,
    required CourtMapper courtMapper,
    required double courtPixelHeight,
    required double minHitIntervalSec,
  }) {
    final rawCandidates = <_HitCandidate>[];
    final minSpeedPxPerSec = math.max(45.0, courtPixelHeight * 0.14);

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

      var angleDeg = 0.0;
      if (speedIn > 1e-3 && speedOut > 1e-3) {
        final cosTheta = ((vxIn * vxOut + vyIn * vyOut) / (speedIn * speedOut))
            .clamp(-1.0, 1.0);
        angleDeg = math.acos(cosTheta) * 180.0 / math.pi;
      }
      final vyReversed = (vyIn > 25 && vyOut < -25) || (vyIn < -25 && vyOut > 25);
      final angleScore = ((angleDeg - 30.0) / 95.0).clamp(0.0, 1.0);

      final dv = _hypot(vxOut - vxIn, vyOut - vyIn);
      final accelScore = (dv / (courtPixelHeight * 1.4)).clamp(0.0, 1.0);
      final speedSurge =
          speedOut > speedIn * 1.35 && speedOut > minSpeedPxPerSec * 1.4;

      // 观察击球后 0.25s 左右的宏观飞行方向（克服单帧高弧起手抖动）
      final macroDy = _computeMacroOutboundDy(seg, i, horizonSec: 0.28);

      // 透视尺度归一化距离 + 宏观出球方向联合判定击球方
      final (hitter, normDist) = _inferHitterPerspectiveAware(
        records: records,
        recordIdx: cur.recordIdx,
        ballImage: cur.image,
        vyOut: vyOut,
        macroDy: macroDy,
        courtMapper: courtMapper,
        courtPixelHeight: courtPixelHeight,
      );
      // normDist 为相对于球员透视身高的无量纲距离（0=手腕中心，1.0=约1个身高范围外）
      final proxScore = normDist != null
          ? (1.0 - (normDist / 1.85)).clamp(0.0, 1.0)
          : 0.35;

      // 严格抑制抛物线自然弧顶（上升转下坠：vyIn < 0 && vyOut > 0）：
      // 自然重力弧顶不会出现横向反转、不会出现速度骤增，且通常高于球员球拍包络
      final xContinuous = vxIn * vxOut >= -400.0;
      final isNaturalApex = vyIn < -15 &&
          vyOut > 15 &&
          !speedSurge &&
          xContinuous &&
          (normDist == null || normDist > 0.72) &&
          dv < courtPixelHeight * 1.35;
      if (isNaturalApex) continue;

      final kinematicPass = angleDeg >= 36.0 ||
          (vyReversed && speedOut >= minSpeedPxPerSec) ||
          (speedSurge && proxScore >= 0.45);
      if (!kinematicPass) continue;

      final score = (angleScore * 0.45) +
          (accelScore * 0.25) +
          (proxScore * 0.30) +
          (vyReversed ? 0.12 : 0.0);

      if (score >= 0.41) {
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

  /// 计算击球候选点后未来 horizonSec（约 0.28s）内的宏观画面 Y 位移。
  static double _computeMacroOutboundDy(
    List<_BallSample> seg,
    int idx, {
    double horizonSec = 0.28,
  }) {
    final t0 = seg[idx].timeSec;
    var targetIdx = idx;
    for (var j = idx + 1; j < seg.length; j++) {
      targetIdx = j;
      if (seg[j].timeSec - t0 >= horizonSec) break;
    }
    return seg[targetIdx].image.y - seg[idx].image.y;
  }

  /// 透视尺度归一化 + 出球宏观方向联合判方：
  /// 1. 依据球员所在深度行的球场透视像素宽度，分别估算上/下场球员的真实像素身高（远小近大），
  ///    把球到球员手腕/头顶球拍区的距离归一化为「身高倍数」；
  /// 2. 结合出球宏观方向（向上飞向远端 -> 强烈偏向 Lower；向下飞向近端 -> 强烈偏向 Upper），
  ///    彻底避免高空球在画面上部被单边误判给上场球员。
  static (PlayerSide, double?) _inferHitterPerspectiveAware({
    required List<DetectionRecord> records,
    required int recordIdx,
    required Point2D ballImage,
    required double vyOut,
    required double macroDy,
    required CourtMapper courtMapper,
    required double courtPixelHeight,
  }) {
    final rec = _nearestRecordWithPlayers(records, recordIdx);

    // 通过球场标准宽度（6.1m）在对应半场的像素宽度，计算 1 米对应的局部像素尺度
    final topWidthPx = courtMapper
        .courtToImage(const Point2D(0, 1.5))
        .distanceTo(courtMapper.courtToImage(const Point2D(CourtConstants.courtWidth, 1.5)));
    final botWidthPx = courtMapper
        .courtToImage(const Point2D(0, 11.5))
        .distanceTo(courtMapper.courtToImage(const Point2D(CourtConstants.courtWidth, 11.5)));
    // 站立持拍高度约 1.8m（脚到头顶/架拍区）
    final upperScalePx = math.max(38.0, (topWidthPx / CourtConstants.courtWidth) * 1.8);
    final lowerScalePx = math.max(55.0, (botWidthPx / CourtConstants.courtWidth) * 1.8);

    double? normalizedDist(PlayerFrameRecord player, double bodyHeightPx) {
      final anchors = <Point2D>[];
      if (player.leftHand != null) anchors.add(player.leftHand!);
      if (player.rightHand != null) anchors.add(player.rightHand!);
      if (player.image != null) {
        final foot = player.image!;
        // 覆盖脚点、腰部、肩部与头顶上方架拍区（近景下场球员像素更高，自动按 bodyHeightPx 伸缩）
        anchors.add(foot);
        anchors.add(Point2D(foot.x, foot.y - bodyHeightPx * 0.55));
        anchors.add(Point2D(foot.x, foot.y - bodyHeightPx * 0.95));
        anchors.add(Point2D(foot.x, foot.y - bodyHeightPx * 1.30));
      }
      if (anchors.isEmpty) return null;
      var best = double.infinity;
      for (final a in anchors) {
        final d = a.distanceTo(ballImage);
        if (d < best) best = d;
      }
      return best / bodyHeightPx;
    }

    final dUpperNorm = normalizedDist(rec.upperPlayer, upperScalePx);
    final dLowerNorm = normalizedDist(rec.lowerPlayer, lowerScalePx);

    // 结合宏观出球方向加权（当球明确飞向下半场时倾向 upper，明确飞向上半场时倾向 lower）
    final dirThresh = courtPixelHeight * 0.08;
    var upperCost = dUpperNorm ?? 2.5;
    var lowerCost = dLowerNorm ?? 2.5;

    if (macroDy > dirThresh) {
      // 球整体向下半场移动 -> 上场球员击出
      upperCost -= 0.42;
      lowerCost += 0.42;
    } else if (macroDy < -dirThresh) {
      // 球整体向上半场移动 -> 下场球员击出
      lowerCost -= 0.42;
      upperCost += 0.42;
    } else if (vyOut > 60) {
      upperCost -= 0.18;
      lowerCost += 0.18;
    } else if (vyOut < -60) {
      lowerCost -= 0.18;
      upperCost += 0.18;
    }

    if (dUpperNorm != null || dLowerNorm != null) {
      if (upperCost <= lowerCost) {
        return (PlayerSide.upper, dUpperNorm);
      }
      return (PlayerSide.lower, dLowerNorm);
    }

    if (macroDy.abs() > dirThresh * 0.5) {
      return macroDy > 0
          ? (PlayerSide.upper, null)
          : (PlayerSide.lower, null);
    }
    return ballImage.y < courtMapper.midHeight
        ? (PlayerSide.upper, null)
        : (PlayerSide.lower, null);
  }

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

  static Point2D _projectHitToCourt({
    required Point2D ballImage,
    required CourtMapper courtMapper,
    required Point2D? hitterCourt,
  }) {
    final raw = courtMapper.imageToCourt(ballImage, roundTo2Decimals: false);
    if (hitterCourt == null) {
      return _clampOutlierCourt(raw);
    }

    final blendedX =
        raw.x.clamp(hitterCourt.x - 1.35, hitterCourt.x + 1.35);
    final blendedY = (raw.y * 0.30 + hitterCourt.y * 0.70)
        .clamp(hitterCourt.y - 1.10, hitterCourt.y + 1.10);

    return Point2D(
      _round2(blendedX.clamp(-0.6, CourtConstants.courtWidth + 0.6)),
      _round2(blendedY.clamp(-0.6, CourtConstants.courtLength + 0.6)),
    );
  }

  static _BallSample _findTerminalLandingSample(
    List<_BallSample> seg, {
    required int startIdx,
  }) {
    if (seg.length - 1 - startIdx >= 3) {
      final n = seg.length;
      final a = seg[n - 3].image.y;
      final b = seg[n - 2].image.y;
      final c = seg[n - 1].image.y;
      if (b > a + 3.0 && c < b - 3.0) {
        return seg[n - 2];
      }
    }
    return seg.last;
  }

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
      final lateralDelta = (rawCur.x - rawLinX).clamp(-0.9, 0.9);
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
