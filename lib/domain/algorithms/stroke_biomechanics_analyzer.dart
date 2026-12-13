import 'dart:math' as math;

import '../models/detection_record.dart';
import '../models/point2d.dart';
import '../models/pose_models.dart';
import '../models/shot_analytics.dart';

/// v1.05 SmashMaster AI 方法蒸馏：端侧纯离线 17 关键点生物力学体检引擎：
/// - 无需 MediaPipe / 云端 Gemini API，直接消费 RallyPaw 已有 COCO 17 关键点（或历史手腕/脚点）；
/// - 身高尺度归一化计算：肘部伸展角、相对击球点高度比、前臂鞭打角速度峰值、架拍准备度与侧身转体；
/// - 结合球种差异给出 0–100 分动作评分与针对性三语离线改进建议。
class StrokeBiomechanicsAnalyzer {
  StrokeBiomechanicsAnalyzer._();

  static List<StrokeBiomechanicsSample> analyzeAll({
    required List<HitEvent> hitEvents,
    required List<ShuttleTrajectorySegment> trajectories,
    required List<DetectionRecord> records,
    Map<int, List<PlayerPose>>? posesByFrame,
    double fps = 30.0,
  }) {
    if (hitEvents.isEmpty) return const [];
    final safeFps = fps > 0 ? fps : 30.0;

    final shotByFrame = <int, ShotType>{};
    for (final t in trajectories) {
      if (t.shotType != null) {
        shotByFrame[t.startFrame] = t.shotType!;
      }
    }

    final recordByFrame = <int, DetectionRecord>{
      for (final r in records) r.frame: r,
    };

    final samples = <StrokeBiomechanicsSample>[];
    for (final hit in hitEvents) {
      final shotType = shotByFrame[hit.frame];
      final sample = posesByFrame != null && posesByFrame.isNotEmpty
          ? _analyzeWithFullPose(
              hit: hit,
              shotType: shotType,
              posesByFrame: posesByFrame,
              recordByFrame: recordByFrame,
              safeFps: safeFps,
            )
          : _analyzeWithRecordFallback(
              hit: hit,
              shotType: shotType,
              records: records,
              recordByFrame: recordByFrame,
              safeFps: safeFps,
            );
      if (sample != null) {
        samples.add(sample);
      }
    }
    return List<StrokeBiomechanicsSample>.unmodifiable(samples);
  }

  static StrokeBiomechanicsSample? _analyzeWithFullPose({
    required HitEvent hit,
    required ShotType? shotType,
    required Map<int, List<PlayerPose>> posesByFrame,
    required Map<int, DetectionRecord> recordByFrame,
    required double safeFps,
  }) {
    final hitRec = recordByFrame[hit.frame];
    final targetFoot = hit.hitter == PlayerSide.upper
        ? hitRec?.upperPlayer.image
        : hitRec?.lowerPlayer.image;

    // 在 [hit.frame - 6, hit.frame + 4] 内收集属于击球方球员的骨架序列
    final windowPoses = <({int frame, PlayerPose pose})>[];
    for (var f = hit.frame - 6; f <= hit.frame + 4; f++) {
      final list = posesByFrame[f];
      if (list == null || list.isEmpty) continue;
      final matched = _matchPlayerPose(
        list,
        side: hit.hitter,
        targetFoot: targetFoot,
      );
      if (matched != null) {
        windowPoses.add((frame: f, pose: matched));
      }
    }
    if (windowPoses.isEmpty) {
      return null;
    }

    // 选择最贴近 hit.frame 的骨架作为击球主骨架
    windowPoses.sort((a, b) => a.frame.compareTo(b.frame));
    var pivot = windowPoses.first;
    var bestFrameDiff = (pivot.frame - hit.frame).abs();
    for (final wp in windowPoses) {
      final diff = (wp.frame - hit.frame).abs();
      if (diff < bestFrameDiff) {
        bestFrameDiff = diff;
        pivot = wp;
      }
    }
    if (bestFrameDiff > 4) return null;

    // 自动判别持拍手（left=9 / right=10）
    final isRightDominant = _detectRightDominant(pivot.pose, hit.ballImage);
    final shIdx = isRightDominant ? 6 : 5;
    final elIdx = isRightDominant ? 8 : 7;
    final wrIdx = isRightDominant ? 10 : 9;

    // 1. 肘部伸展角（取 hit.frame ± 1 内最大有效肩-肘-腕夹角）
    double? bestElbowDeg;
    for (final wp in windowPoses) {
      if ((wp.frame - hit.frame).abs() > 1) continue;
      final angle = _elbowAngle(wp.pose, shIdx, elIdx, wrIdx);
      if (angle != null && (bestElbowDeg == null || angle > bestElbowDeg)) {
        bestElbowDeg = angle;
      }
    }
    bestElbowDeg ??= _elbowAngle(pivot.pose, shIdx, elIdx, wrIdx);

    // 2. 相对击球点高度比 (ankleY - wristY) / bodyHeight
    final heightRatio = _computeContactHeightRatio(
      pivot.pose,
      wristIdx: wrIdx,
    );

    // 3. 前臂鞭打角速度峰值（°/s）
    double? maxSnapVel;
    final forearmSeries = <({int frame, double angleRad})>[];
    for (final wp in windowPoses) {
      if (wp.frame < hit.frame - 4 || wp.frame > hit.frame + 1) continue;
      final kps = wp.pose.keypoints;
      if (kps.length <= wrIdx) continue;
      final el = kps[elIdx];
      final wr = kps[wrIdx];
      if (!el.isValid || !wr.isValid) continue;
      forearmSeries.add((
        frame: wp.frame,
        angleRad: math.atan2(wr.y - el.y, wr.x - el.x),
      ));
    }
    for (var i = 1; i < forearmSeries.length; i++) {
      final df = forearmSeries[i].frame - forearmSeries[i - 1].frame;
      if (df <= 0) continue;
      var dTheta =
          (forearmSeries[i].angleRad - forearmSeries[i - 1].angleRad).abs();
      if (dTheta > math.pi) dTheta = 2.0 * math.pi - dTheta;
      final velDeg = (dTheta * 180.0 / math.pi) / (df / safeFps);
      if (velDeg.isFinite && (maxSnapVel == null || velDeg > maxSnapVel)) {
        maxSnapVel = velDeg;
      }
    }

    // 4. 架拍准备度 & 侧身转体幅度
    var prepChecked = false;
    var prepReady = false;
    var minShoulderW = double.infinity;
    var maxShoulderW = 0.0;
    for (final wp in windowPoses) {
      final kps = wp.pose.keypoints;
      if (kps.length < 13) continue;
      final ls = kps[5];
      final rs = kps[6];
      if (ls.isValid && rs.isValid) {
        final w = (ls.x - rs.x).abs();
        if (w > 4.0) {
          if (w < minShoulderW) minShoulderW = w;
          if (w > maxShoulderW) maxShoulderW = w;
        }
      }
      if (wp.frame >= hit.frame - 5 && wp.frame <= hit.frame) {
        final sh = kps[shIdx];
        final wr = kps[wrIdx];
        if (sh.isValid && wr.isValid) {
          prepChecked = true;
          if (wr.y <= sh.y + 12.0) {
            prepReady = true;
          }
        }
      }
    }
    if (!prepChecked) prepReady = true;

    double? torsoDeg;
    if (maxShoulderW > 8.0 && minShoulderW < double.infinity) {
      final cosPhi = (minShoulderW / maxShoulderW).clamp(0.25, 0.995);
      torsoDeg = (math.acos(cosPhi) * 180.0 / math.pi).clamp(5.0, 70.0);
    }

    final scored = _scoreAndDiagnose(
      shotType: shotType,
      elbowDeg: bestElbowDeg,
      heightRatio: heightRatio,
      snapVel: maxSnapVel,
      torsoDeg: torsoDeg,
      prepReady: prepReady,
    );

    return StrokeBiomechanicsSample(
      frame: hit.frame,
      rallyId: hit.rallyId,
      hitter: hit.hitter,
      shotType: shotType,
      dominantArm: isRightDominant ? 'right' : 'left',
      elbowExtensionDeg: bestElbowDeg,
      contactHeightRatio: heightRatio,
      snapAngularVelDegPerSec: maxSnapVel,
      torsoRotationDeg: torsoDeg,
      preparationReady: prepReady,
      hasFullSkeleton: true,
      overallScore: scored.score,
      tips: scored.tips,
    );
  }

  /// 历史记录（仅存 detections.jsonl 手腕点与脚点）的兼容降级生物力学估算。
  static StrokeBiomechanicsSample? _analyzeWithRecordFallback({
    required HitEvent hit,
    required ShotType? shotType,
    required List<DetectionRecord> records,
    required Map<int, DetectionRecord> recordByFrame,
    required double safeFps,
  }) {
    final rec = recordByFrame[hit.frame];
    if (rec == null) return null;
    final pRec =
        hit.hitter == PlayerSide.upper ? rec.upperPlayer : rec.lowerPlayer;
    final foot = pRec.image;
    final lh = pRec.leftHand;
    final rh = pRec.rightHand;
    if (foot == null && lh == null && rh == null) return null;

    var isRight = true;
    Point2D? wrist = rh ?? lh;
    if (lh != null && rh != null) {
      if (lh.distanceTo(hit.ballImage) < rh.distanceTo(hit.ballImage)) {
        isRight = false;
        wrist = lh;
      }
    } else if (lh != null) {
      isRight = false;
      wrist = lh;
    }

    double? heightRatio;
    if (foot != null && wrist != null) {
      // 粗略以半场透视经验身高作分母归一化
      final approxBodyH = hit.hitter == PlayerSide.upper ? 72.0 : 108.0;
      heightRatio = ((foot.y - wrist.y) / approxBodyH).clamp(0.2, 1.65);
    }

    // 腕点线速度替代鞭打评分
    double? snapProxy;
    final prevRec = recordByFrame[hit.frame - 1];
    if (prevRec != null && wrist != null) {
      final pPrev =
          hit.hitter == PlayerSide.upper ? prevRec.upperPlayer : prevRec.lowerPlayer;
      final prevW = isRight ? pPrev.rightHand : pPrev.leftHand;
      if (prevW != null) {
        snapProxy = (wrist.distanceTo(prevW) * safeFps * 1.8).clamp(40.0, 950.0);
      }
    }

    final scored = _scoreAndDiagnose(
      shotType: shotType,
      elbowDeg: null,
      heightRatio: heightRatio,
      snapVel: snapProxy,
      torsoDeg: null,
      prepReady: true,
    );

    return StrokeBiomechanicsSample(
      frame: hit.frame,
      rallyId: hit.rallyId,
      hitter: hit.hitter,
      shotType: shotType,
      dominantArm: isRight ? 'right' : 'left',
      contactHeightRatio: heightRatio,
      snapAngularVelDegPerSec: snapProxy,
      hasFullSkeleton: false,
      overallScore: scored.score,
      tips: scored.tips,
    );
  }

  static PlayerPose? _matchPlayerPose(
    List<PlayerPose> poses, {
    required PlayerSide side,
    Point2D? targetFoot,
  }) {
    PlayerPose? best;
    var bestDist = double.infinity;
    for (final p in poses) {
      final foot = p.footCentroid;
      if (foot == null) continue;
      if (targetFoot != null) {
        final d = foot.distanceTo(targetFoot);
        if (d < bestDist) {
          bestDist = d;
          best = p;
        }
      } else {
        best ??= p;
      }
    }
    return bestDist <= 140.0 || targetFoot == null ? best : null;
  }

  static bool _detectRightDominant(PlayerPose pose, Point2D ballImage) {
    final lh = pose.leftHand;
    final rh = pose.rightHand;
    if (lh != null && rh != null) {
      return rh.distanceTo(ballImage) <= lh.distanceTo(ballImage);
    }
    if (lh != null && rh == null) return false;
    return true;
  }

  static double? _elbowAngle(
    PlayerPose pose,
    int shIdx,
    int elIdx,
    int wrIdx,
  ) {
    final kps = pose.keypoints;
    if (kps.length <= wrIdx) return null;
    final sh = kps[shIdx];
    final el = kps[elIdx];
    final wr = kps[wrIdx];
    if (!sh.isValid || !el.isValid || !wr.isValid) return null;

    final v1x = sh.x - el.x;
    final v1y = sh.y - el.y;
    final v2x = wr.x - el.x;
    final v2y = wr.y - el.y;
    final n1 = math.sqrt(v1x * v1x + v1y * v1y);
    final n2 = math.sqrt(v2x * v2x + v2y * v2y);
    if (n1 < 4.0 || n2 < 4.0) return null;

    final cosT = ((v1x * v2x + v1y * v2y) / (n1 * n2)).clamp(-1.0, 1.0);
    return math.acos(cosT) * 180.0 / math.pi;
  }

  static double? _computeContactHeightRatio(
    PlayerPose pose, {
    required int wristIdx,
  }) {
    final kps = pose.keypoints;
    if (kps.length <= 16) return null;
    final wr = kps[wristIdx];
    if (!wr.isValid) return null;

    final la = kps[15];
    final ra = kps[16];
    if (!la.isValid && !ra.isValid) return null;
    final ankleY = (la.isValid && ra.isValid)
        ? (la.y + ra.y) * 0.5
        : (la.isValid ? la.y : ra.y);

    double? bodyH;
    final nose = kps[0];
    if (nose.isValid && ankleY - nose.y > 20.0) {
      bodyH = ankleY - nose.y;
    } else {
      final ls = kps[5];
      final rs = kps[6];
      if (ls.isValid || rs.isValid) {
        final shY = (ls.isValid && rs.isValid)
            ? (ls.y + rs.y) * 0.5
            : (ls.isValid ? ls.y : rs.y);
        if (ankleY - shY > 16.0) {
          bodyH = (ankleY - shY) * 1.22;
        }
      }
    }
    if (bodyH == null || bodyH < 20.0) return null;
    return ((ankleY - wr.y) / bodyH).clamp(0.15, 1.75);
  }

  static ({double score, List<BiomechanicsTipCode> tips}) _scoreAndDiagnose({
    required ShotType? shotType,
    required double? elbowDeg,
    required double? heightRatio,
    required double? snapVel,
    required double? torsoDeg,
    required bool prepReady,
  }) {
    final isOverhead = shotType == ShotType.smash ||
        shotType == ShotType.clear ||
        shotType == ShotType.drop;

    // 1. 肘部伸展分（上手球 165°+ 为满分；平抽/网前自然屈肘 120°+ 亦给高分）
    final elbowScore = elbowDeg == null
        ? 0.72
        : (isOverhead
            ? ((elbowDeg - 110.0) / 58.0).clamp(0.15, 1.0)
            : ((elbowDeg - 95.0) / 50.0).clamp(0.35, 1.0));

    // 2. 击球点高度分（上手球 1.25+ 满分；下手网前/挑球 0.85+ 即可）
    final heightScore = heightRatio == null
        ? 0.70
        : (isOverhead
            ? ((heightRatio - 0.80) / 0.48).clamp(0.15, 1.0)
            : ((heightRatio - 0.50) / 0.45).clamp(0.40, 1.0));

    // 3. 鞭打角速度分
    final snapScore = snapVel == null
        ? 0.70
        : ((snapVel - 120.0) / 480.0).clamp(0.20, 1.0);

    // 4. 转体与架拍准备度
    final torsoScore = torsoDeg == null
        ? 0.72
        : ((torsoDeg - 8.0) / 34.0).clamp(0.30, 1.0);
    final prepScore = isOverhead ? (prepReady ? 1.0 : 0.35) : 0.90;

    final weighted = (elbowScore * 0.32 +
            heightScore * 0.28 +
            snapScore * 0.22 +
            torsoScore * 0.10 +
            prepScore * 0.08) *
        100.0;

    final tips = <BiomechanicsTipCode>[];
    if (isOverhead && !prepReady) {
      tips.add(BiomechanicsTipCode.prepareEarlier);
    }
    if (elbowDeg != null &&
        ((isOverhead && elbowDeg < 146.0) || (!isOverhead && elbowDeg < 112.0))) {
      tips.add(BiomechanicsTipCode.extendElbowMore);
    }
    if (heightRatio != null && isOverhead && heightRatio < 1.10) {
      tips.add(BiomechanicsTipCode.contactHigher);
    }
    if (snapVel != null && isOverhead && snapVel < 260.0) {
      tips.add(BiomechanicsTipCode.fasterWristSnap);
    }
    if (torsoDeg != null && isOverhead && torsoDeg < 18.0) {
      tips.add(BiomechanicsTipCode.turnTorsoMore);
    }

    if (tips.isEmpty) {
      tips.add(BiomechanicsTipCode.goodForm);
    } else if (tips.length > 2) {
      tips.removeRange(2, tips.length);
    }

    return (
      score: weighted.clamp(25.0, 99.0),
      tips: List<BiomechanicsTipCode>.unmodifiable(tips),
    );
  }
}
