import 'dart:math' as math;

import '../../core/constants/court_constants.dart';
import 'point2d.dart';

/// 球员所属半场（上半场 y < 6.7m / 下半场 y >= 6.7m）。
enum PlayerSide {
  upper('upper'),
  lower('lower');

  const PlayerSide(this.id);
  final String id;

  PlayerSide get opposite =>
      this == PlayerSide.upper ? PlayerSide.lower : PlayerSide.upper;
}

/// v1.0.3 羽毛球球种分类（含发小球/发后场球细分，共 8 类）。
enum ShotType {
  serveShort('serve_short'),
  serveDeep('serve_deep'),
  clear('clear'),
  drop('drop'),
  smash('smash'),
  drive('drive'),
  lift('lift'),
  netShot('net_shot');

  const ShotType(this.id);
  final String id;

  bool get isServe => this == ShotType.serveShort || this == ShotType.serveDeep;

  String get i18nKey => switch (this) {
        ShotType.serveShort => 'shot_serve_short',
        ShotType.serveDeep => 'shot_serve_deep',
        ShotType.clear => 'shot_clear',
        ShotType.drop => 'shot_drop',
        ShotType.smash => 'shot_smash',
        ShotType.drive => 'shot_drive',
        ShotType.lift => 'shot_lift',
        ShotType.netShot => 'shot_net',
      };
}

/// 单次击球事件记录（包含击球点球场投影、击球瞬间双方站位与运动学特征）。
class HitEvent {
  const HitEvent({
    required this.frame,
    required this.timeSec,
    required this.hitter,
    required this.ballImage,
    required this.hitCourtPosition,
    this.rallyId,
    this.upperPlayerCourt,
    this.lowerPlayerCourt,
    this.outboundSpeedPxPerSec = 0.0,
    this.directionChangeDeg = 0.0,
    this.confidence = 0.0,
  });

  final int frame;
  final double timeSec;
  final int? rallyId;
  final PlayerSide hitter;
  final Point2D ballImage;

  /// 经单目高度视差修正后的击球点球场坐标（单位：米）。
  final Point2D hitCourtPosition;

  /// 击球瞬间上半场球员的球场脚点坐标（米）。
  final Point2D? upperPlayerCourt;

  /// 击球瞬间下半场球员的球场脚点坐标（米）。
  final Point2D? lowerPlayerCourt;

  /// 出球初速度（像素/秒，用于评估击球力度）。
  final double outboundSpeedPxPerSec;

  /// 击球前后速度偏转角（度）。
  final double directionChangeDeg;

  /// 综合置信度 [0, 1]。
  final double confidence;

  Point2D? get hitterCourtPosition =>
      hitter == PlayerSide.upper ? upperPlayerCourt : lowerPlayerCourt;

  Point2D? get receiverCourtPosition =>
      hitter == PlayerSide.upper ? lowerPlayerCourt : upperPlayerCourt;

  Map<String, dynamic> toJson() => {
        'frame': frame,
        'time_sec': double.parse(timeSec.toStringAsFixed(3)),
        if (rallyId != null) 'rally_id': rallyId,
        'hitter': hitter.id,
        'ball_image': ballImage.toList(),
        'hit_court': hitCourtPosition.toList(fractionDigits: 2),
        'upper_player_court': upperPlayerCourt?.toList(fractionDigits: 2),
        'lower_player_court': lowerPlayerCourt?.toList(fractionDigits: 2),
        'outbound_speed_px_s':
            double.parse(outboundSpeedPxPerSec.toStringAsFixed(1)),
        'direction_change_deg':
            double.parse(directionChangeDeg.toStringAsFixed(1)),
        'confidence': double.parse(confidence.toStringAsFixed(3)),
      };
}

/// 羽毛球落点 / 回合回球落区记录。
class LandingPoint {
  const LandingPoint({
    required this.frame,
    required this.timeSec,
    required this.courtPosition,
    required this.imagePosition,
    required this.targetHalf,
    required this.inDoublesCourt,
    required this.inSinglesCourt,
    required this.isTerminalLanding,
    this.rallyId,
    this.fromHitter,
  });

  final int frame;
  final double timeSec;
  final int? rallyId;

  /// 落点球场坐标（单位：米；界外球可能超出 [0,6.10] x [0,13.40]）。
  final Point2D courtPosition;
  final Point2D imagePosition;

  /// 球落向的半场（upper: y < 6.7m, lower: y >= 6.7m）。
  final PlayerSide targetHalf;

  /// 击出该球的球员半场（若可判定）。
  final PlayerSide? fromHitter;

  /// 是否落在双打有效界内。
  final bool inDoublesCourt;

  /// 是否落在单打有效界内。
  final bool inSinglesCourt;

  /// `true` 表示回合末段触地/终结落点；`false` 表示回合中对方回击截停落区。
  final bool isTerminalLanding;

  Map<String, dynamic> toJson() => {
        'frame': frame,
        'time_sec': double.parse(timeSec.toStringAsFixed(3)),
        if (rallyId != null) 'rally_id': rallyId,
        'court': courtPosition.toList(fractionDigits: 2),
        'image': imagePosition.toList(),
        'target_half': targetHalf.id,
        if (fromHitter != null) 'from_hitter': fromHitter!.id,
        'in_doubles_court': inDoublesCourt,
        'in_singles_court': inSinglesCourt,
        'is_terminal_landing': isTerminalLanding,
      };
}

/// 单拍羽毛球飞行轨迹段（投影到标准球场 2D 平面 + v1.0.3 球种与发球区标注）。
class ShuttleTrajectorySegment {
  const ShuttleTrajectorySegment({
    required this.startFrame,
    required this.endFrame,
    required this.courtPoints,
    this.rallyId,
    this.hitter,
    this.landingPoint,
    this.isTerminal = false,
    this.shotType,
    this.serveZone,
    this.isCrossCourt = false,
    this.flightDurationSec = 0.0,
    this.courtDistanceM = 0.0,
    this.avgCourtSpeedMps = 0.0,
    this.arcRatio = 0.0,
    this.shotConfidence = 0.0,
    this.estimatedLaunchSpeedKmh,
    this.avgFlightSpeedKmh,
    this.speedConfidence = 0.0,
    this.trajectory3D,
  });

  final int? rallyId;
  final int startFrame;
  final int endFrame;
  final PlayerSide? hitter;
  final List<Point2D> courtPoints;
  final Point2D? landingPoint;
  final bool isTerminal;

  /// v1.0.3 球种分类结果。
  final ShotType? shotType;

  /// v1.0.3 发球目标 1~5 号区（非发球为 null）：
  /// 1=网前内角T字区, 2=网前中路, 3=网前外角, 4=后场外角, 5=后场内角。
  final int? serveZone;

  /// 是否斜线球（横向跨度 >= 2.2m）。
  final bool isCrossCourt;

  final double flightDurationSec;
  final double courtDistanceM;
  final double avgCourtSpeedMps;
  final double arcRatio;
  final double shotConfidence;

  /// v1.04 推算离拍出球初速（km/h，羽毛球行业默认测速口径）。
  final double? estimatedLaunchSpeedKmh;

  /// v1.04 3D 飞行全程平均球速（km/h，辅助参照）。
  final double? avgFlightSpeedKmh;

  /// v1.04 测速置信度 [0, 1]。
  final double speedConfidence;

  /// v1.05 MonoTrack 3D 物理飞行轨迹与过网净高剖面。
  final Trajectory3DProfile? trajectory3D;

  Map<String, dynamic> toJson() => {
        if (rallyId != null) 'rally_id': rallyId,
        'start_frame': startFrame,
        'end_frame': endFrame,
        if (hitter != null) 'hitter': hitter!.id,
        if (shotType != null) 'shot_type': shotType!.id,
        if (serveZone != null) 'serve_zone': serveZone,
        'is_cross_court': isCrossCourt,
        'flight_duration_sec': double.parse(flightDurationSec.toStringAsFixed(3)),
        'court_distance_m': double.parse(courtDistanceM.toStringAsFixed(2)),
        'avg_court_speed_mps': double.parse(avgCourtSpeedMps.toStringAsFixed(2)),
        'arc_ratio': double.parse(arcRatio.toStringAsFixed(3)),
        'shot_confidence': double.parse(shotConfidence.toStringAsFixed(3)),
        if (estimatedLaunchSpeedKmh != null)
          'estimated_launch_speed_kmh':
              double.parse(estimatedLaunchSpeedKmh!.toStringAsFixed(1)),
        if (avgFlightSpeedKmh != null)
          'avg_flight_speed_kmh':
              double.parse(avgFlightSpeedKmh!.toStringAsFixed(1)),
        'speed_confidence': double.parse(speedConfidence.toStringAsFixed(3)),
        if (trajectory3D != null) 'trajectory_3d': trajectory3D!.toJson(),
        'court_points':
            courtPoints.map((p) => p.toList(fractionDigits: 2)).toList(),
        'landing_point': landingPoint?.toList(fractionDigits: 2),
        'is_terminal': isTerminal,
      };
}

/// v1.05 单目 MonoTrack 3D 空间轨迹采样点（标准球场坐标系：x 宽 0..6.1m, y 长 0..13.4m, z 高度 ≥ 0m）。
class Point3D {
  const Point3D({
    required this.x,
    required this.y,
    required this.z,
    this.timeSec = 0.0,
  });

  final double x;
  final double y;
  final double z;
  final double timeSec;

  Map<String, dynamic> toJson() => {
        'x': double.parse(x.toStringAsFixed(2)),
        'y': double.parse(y.toStringAsFixed(2)),
        'z': double.parse(z.toStringAsFixed(2)),
        't': double.parse(timeSec.toStringAsFixed(3)),
      };
}

/// v1.05 MonoTrack 单拍 3D 物理飞行剖面（RK4 气动阻力方程 + 隐式相机标定重投影求解）。
class Trajectory3DProfile {
  const Trajectory3DProfile({
    required this.points3D,
    required this.launchSpeed3DKmh,
    required this.launchElevationDeg,
    required this.apexHeightM,
    this.netClearanceM,
    this.reprojectionErrorPx = 0.0,
    this.estimatedDragLengthM = 4.6,
  });

  final List<Point3D> points3D;

  /// 3D 空间真实合初速（km/h）。
  final double launchSpeed3DKmh;

  /// 离拍俯仰角（度，正值向上挑/高远，负值向下压杀）。
  final double launchElevationDeg;

  /// 飞行最高点离地高度（米）。
  final double apexHeightM;

  /// 过网净高（球过 y=6.7m 网面时高度与 1.524m 网高的差值，米）。
  final double? netClearanceM;

  /// 优化后 3D→2D 平均像素重投影误差。
  final double reprojectionErrorPx;

  /// 拟合得到的等效空气阻力特征长度 L_drag（米）。
  final double estimatedDragLengthM;

  Map<String, dynamic> toJson() => {
        'launch_speed_3d_kmh':
            double.parse(launchSpeed3DKmh.toStringAsFixed(1)),
        'launch_elevation_deg':
            double.parse(launchElevationDeg.toStringAsFixed(1)),
        'apex_height_m': double.parse(apexHeightM.toStringAsFixed(2)),
        if (netClearanceM != null)
          'net_clearance_m': double.parse(netClearanceM!.toStringAsFixed(2)),
        'reprojection_error_px':
            double.parse(reprojectionErrorPx.toStringAsFixed(2)),
        'drag_length_m': double.parse(estimatedDragLengthM.toStringAsFixed(2)),
        'points_3d': points3D.map((e) => e.toJson()).toList(growable: false),
      };
}

/// v1.05 击球动作生物力学体检诊断码（离线多语映射）。
enum BiomechanicsTipCode {
  goodForm('bio_tip_good_form'),
  extendElbowMore('bio_tip_extend_elbow'),
  contactHigher('bio_tip_contact_higher'),
  fasterWristSnap('bio_tip_faster_snap'),
  prepareEarlier('bio_tip_prepare_earlier'),
  turnTorsoMore('bio_tip_turn_torso');

  const BiomechanicsTipCode(this.i18nKey);
  final String i18nKey;
}

/// v1.05 SmashMaster AI 离线动作生物力学单拍体检样本。
class StrokeBiomechanicsSample {
  const StrokeBiomechanicsSample({
    required this.frame,
    required this.hitter,
    required this.overallScore,
    this.rallyId,
    this.shotType,
    this.dominantArm = 'right',
    this.elbowExtensionDeg,
    this.contactHeightRatio,
    this.snapAngularVelDegPerSec,
    this.torsoRotationDeg,
    this.preparationReady = true,
    this.hasFullSkeleton = true,
    this.tips = const [],
  });

  final int frame;
  final int? rallyId;
  final PlayerSide hitter;
  final ShotType? shotType;
  final String dominantArm;

  /// 击球瞬间肘部伸展角（肩-肘-腕，度）。
  final double? elbowExtensionDeg;

  /// 相对身高归一化的击球点高度比（(踝Y - 腕Y) / (踝Y - 鼻Y)）。
  final double? contactHeightRatio;

  /// 击球瞬间前臂鞭打角速度峰值（度/秒）。
  final double? snapAngularVelDegPerSec;

  /// 架拍到击球阶段转体幅度代理（度）。
  final double? torsoRotationDeg;

  /// 架拍期腕/肘是否有效抬高至肩线之上。
  final bool preparationReady;

  /// 是否具备完整 17 关键点骨架（历史记录仅手腕点回算时为 false）。
  final bool hasFullSkeleton;

  /// 动作综合体检得分 [0, 100]。
  final double overallScore;

  final List<BiomechanicsTipCode> tips;

  Map<String, dynamic> toJson() => {
        'frame': frame,
        if (rallyId != null) 'rally_id': rallyId,
        'hitter': hitter.id,
        if (shotType != null) 'shot_type': shotType!.id,
        'dominant_arm': dominantArm,
        if (elbowExtensionDeg != null)
          'elbow_extension_deg':
              double.parse(elbowExtensionDeg!.toStringAsFixed(1)),
        if (contactHeightRatio != null)
          'contact_height_ratio':
              double.parse(contactHeightRatio!.toStringAsFixed(3)),
        if (snapAngularVelDegPerSec != null)
          'snap_angular_vel_deg_s':
              double.parse(snapAngularVelDegPerSec!.toStringAsFixed(1)),
        if (torsoRotationDeg != null)
          'torso_rotation_deg':
              double.parse(torsoRotationDeg!.toStringAsFixed(1)),
        'preparation_ready': preparationReady,
        'has_full_skeleton': hasFullSkeleton,
        'overall_score': double.parse(overallScore.toStringAsFixed(1)),
        'tips': tips.map((t) => t.name).toList(growable: false),
      };
}

/// v1.05 单方球员动作生物力学综合汇总。
class PlayerBiomechanicsSummary {
  const PlayerBiomechanicsSummary({
    required this.side,
    this.sampleCount = 0,
    this.avgOverallScore = 0.0,
    this.avgElbowExtensionDeg = 0.0,
    this.avgContactHeightRatio = 0.0,
    this.avgSnapAngularVelDegPerSec = 0.0,
    this.avgTorsoRotationDeg = 0.0,
    this.preparationReadyRatio = 0.0,
    this.topTips = const [],
  });

  final PlayerSide side;
  final int sampleCount;
  final double avgOverallScore;
  final double avgElbowExtensionDeg;
  final double avgContactHeightRatio;
  final double avgSnapAngularVelDegPerSec;
  final double avgTorsoRotationDeg;
  final double preparationReadyRatio;
  final List<BiomechanicsTipCode> topTips;

  static PlayerBiomechanicsSummary emptyFor(PlayerSide side) =>
      PlayerBiomechanicsSummary(side: side);

  factory PlayerBiomechanicsSummary.fromSamples(
    PlayerSide side,
    List<StrokeBiomechanicsSample> samples,
  ) {
    final mine = samples.where((s) => s.hitter == side).toList(growable: false);
    if (mine.isEmpty) return PlayerBiomechanicsSummary.emptyFor(side);

    var sumScore = 0.0;
    var sumElbow = 0.0;
    var cntElbow = 0;
    var sumHeight = 0.0;
    var cntHeight = 0;
    var sumSnap = 0.0;
    var cntSnap = 0;
    var sumTorso = 0.0;
    var cntTorso = 0;
    var prepOk = 0;
    final tipCounts = <BiomechanicsTipCode, int>{};

    for (final s in mine) {
      sumScore += s.overallScore;
      if (s.elbowExtensionDeg != null) {
        sumElbow += s.elbowExtensionDeg!;
        cntElbow++;
      }
      if (s.contactHeightRatio != null) {
        sumHeight += s.contactHeightRatio!;
        cntHeight++;
      }
      if (s.snapAngularVelDegPerSec != null) {
        sumSnap += s.snapAngularVelDegPerSec!;
        cntSnap++;
      }
      if (s.torsoRotationDeg != null) {
        sumTorso += s.torsoRotationDeg!;
        cntTorso++;
      }
      if (s.preparationReady) prepOk++;
      for (final tip in s.tips) {
        if (tip == BiomechanicsTipCode.goodForm) continue;
        tipCounts[tip] = (tipCounts[tip] ?? 0) + 1;
      }
    }

    final sortedTips = tipCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final top = sortedTips.isNotEmpty
        ? sortedTips.take(2).map((e) => e.key).toList(growable: false)
        : const [BiomechanicsTipCode.goodForm];

    final n = mine.length;
    return PlayerBiomechanicsSummary(
      side: side,
      sampleCount: n,
      avgOverallScore: sumScore / n,
      avgElbowExtensionDeg: cntElbow > 0 ? sumElbow / cntElbow : 0.0,
      avgContactHeightRatio: cntHeight > 0 ? sumHeight / cntHeight : 0.0,
      avgSnapAngularVelDegPerSec: cntSnap > 0 ? sumSnap / cntSnap : 0.0,
      avgTorsoRotationDeg: cntTorso > 0 ? sumTorso / cntTorso : 0.0,
      preparationReadyRatio: prepOk / n,
      topTips: List<BiomechanicsTipCode>.unmodifiable(top),
    );
  }

  Map<String, dynamic> toJson() => {
        'side': side.id,
        'sample_count': sampleCount,
        'avg_overall_score':
            double.parse(avgOverallScore.toStringAsFixed(1)),
        'avg_elbow_extension_deg':
            double.parse(avgElbowExtensionDeg.toStringAsFixed(1)),
        'avg_contact_height_ratio':
            double.parse(avgContactHeightRatio.toStringAsFixed(3)),
        'avg_snap_angular_vel_deg_s':
            double.parse(avgSnapAngularVelDegPerSec.toStringAsFixed(1)),
        'avg_torso_rotation_deg':
            double.parse(avgTorsoRotationDeg.toStringAsFixed(1)),
        'preparation_ready_ratio':
            double.parse(preparationReadyRatio.toStringAsFixed(3)),
        'top_tips': topTips.map((e) => e.name).toList(growable: false),
      };
}

/// v1.04 最快击球榜条目。
class FastestShotEntry {
  const FastestShotEntry({
    required this.frame,
    required this.hitter,
    required this.launchSpeedKmh,
    this.rallyId,
    this.shotType,
    this.avgFlightSpeedKmh,
    this.confidence = 0.0,
  });

  final int frame;
  final int? rallyId;
  final PlayerSide hitter;
  final ShotType? shotType;
  final double launchSpeedKmh;
  final double? avgFlightSpeedKmh;
  final double confidence;

  Map<String, dynamic> toJson() => {
        'frame': frame,
        if (rallyId != null) 'rally_id': rallyId,
        'hitter': hitter.id,
        if (shotType != null) 'shot_type': shotType!.id,
        'launch_speed_kmh': double.parse(launchSpeedKmh.toStringAsFixed(1)),
        if (avgFlightSpeedKmh != null)
          'avg_flight_speed_kmh':
              double.parse(avgFlightSpeedKmh!.toStringAsFixed(1)),
        'confidence': double.parse(confidence.toStringAsFixed(3)),
      };
}

/// 单拍移动与效率原始采样（便于按回合实时重算平均击球移动距离与效率对比）。
class ShotMovementSample {
  const ShotMovementSample({
    required this.frame,
    required this.hitter,
    required this.selfPathDistanceM,
    required this.reactDisplacementM,
    required this.reactPathDistanceM,
    required this.forcedOpponentDistanceM,
    required this.arrivalSpeedMps,
    required this.placementQuality,
    this.rallyId,
  });

  final int frame;
  final int? rallyId;
  final PlayerSide hitter;

  /// 球员完成本拍的累计路径跑动距离（米，包含回中+启动）。
  final double selfPathDistanceM;

  /// 对手击球瞬间 -> 我方击球瞬间的直线净位移（米）。
  final double reactDisplacementM;

  /// 对手击球瞬间 -> 我方击球瞬间的实际折线路径距离（米）。
  final double reactPathDistanceM;

  /// 本拍迫使对手在下一拍移动的距离（米，若为回合最后一拍则为 0）。
  final double forcedOpponentDistanceM;

  /// 击球瞬间的球员残余移动速度（m/s）。
  final double arrivalSpeedMps;

  /// 落点边角压迫度与界内质量分 [0, 1]。
  final double placementQuality;
}

/// v1.0.3 九宫格落点占比统计（行：0=前场网前 / 1=中场 / 2=后场底线；列：0=左 / 1=中 / 2=右）。
class LandingZoneStats {
  const LandingZoneStats({
    this.gridCounts = const [0, 0, 0, 0, 0, 0, 0, 0, 0],
    this.gridRatios = const [0, 0, 0, 0, 0, 0, 0, 0, 0],
    this.inCourtCount = 0,
    this.outBackCount = 0,
    this.outLeftCount = 0,
    this.outRightCount = 0,
    this.spreadEntropy = 0.0,
  });

  static const empty = LandingZoneStats();

  /// 长度固定为 9，索引 `row * 3 + col`（row: 0前/1中/2后，col: 0左/1中/2右）。
  final List<int> gridCounts;
  final List<double> gridRatios;
  final int inCourtCount;
  final int outBackCount;
  final int outLeftCount;
  final int outRightCount;

  /// 归一化香农熵 [0, 1]，衡量九宫格落点分散度 / 调动充分度。
  final double spreadEntropy;

  int get outTotalCount => outBackCount + outLeftCount + outRightCount;
  int get totalCount => inCourtCount + outTotalCount;

  double get frontRatio => gridRatios[0] + gridRatios[1] + gridRatios[2];
  double get midRatio => gridRatios[3] + gridRatios[4] + gridRatios[5];
  double get backRatio => gridRatios[6] + gridRatios[7] + gridRatios[8];

  double get leftRatio => gridRatios[0] + gridRatios[3] + gridRatios[6];
  double get centerRatio => gridRatios[1] + gridRatios[4] + gridRatios[7];
  double get rightRatio => gridRatios[2] + gridRatios[5] + gridRatios[8];

  int countAt(int row, int col) => gridCounts[row * 3 + col];
  double ratioAt(int row, int col) => gridRatios[row * 3 + col];

  /// 根据一组落点实时计算九宫格占比、出界归因与归一化分散度熵。
  factory LandingZoneStats.fromLandings(Iterable<LandingPoint> points) {
    final counts = List<int>.filled(9, 0);
    var inCount = 0;
    var outBack = 0;
    var outLeft = 0;
    var outRight = 0;

    const w = CourtConstants.courtWidth;
    const l = CourtConstants.courtLength;
    const netY = CourtConstants.netY;

    for (final lp in points) {
      final p = lp.courtPosition;
      if (!lp.inDoublesCourt) {
        if (p.y < 0.0 || p.y > l) {
          outBack++;
        } else if (p.x < 0.0) {
          outLeft++;
        } else {
          outRight++;
        }
        continue;
      }

      inCount++;
      final depthFromNet = (p.y - netY).abs();
      final row = depthFromNet < 2.20
          ? 0
          : (depthFromNet < 4.60 ? 1 : 2);
      final col = p.x < w / 3.0 ? 0 : (p.x <= w * 2.0 / 3.0 ? 1 : 2);
      counts[row * 3 + col]++;
    }

    final ratios = List<double>.generate(
      9,
      (i) => inCount > 0 ? counts[i] / inCount : 0.0,
      growable: false,
    );

    var entropy = 0.0;
    if (inCount > 0) {
      for (final r in ratios) {
        if (r > 1e-9) {
          entropy -= r * math.log(r);
        }
      }
      entropy = (entropy / math.log(9.0)).clamp(0.0, 1.0);
    }

    return LandingZoneStats(
      gridCounts: List<int>.unmodifiable(counts),
      gridRatios: List<double>.unmodifiable(ratios),
      inCourtCount: inCount,
      outBackCount: outBack,
      outLeftCount: outLeft,
      outRightCount: outRight,
      spreadEntropy: double.parse(entropy.toStringAsFixed(3)),
    );
  }

  Map<String, dynamic> toJson() => {
        'grid_counts': gridCounts,
        'grid_ratios': gridRatios
            .map((r) => double.parse(r.toStringAsFixed(4)))
            .toList(),
        'in_court_count': inCourtCount,
        'out_back_count': outBackCount,
        'out_left_count': outLeftCount,
        'out_right_count': outRightCount,
        'spread_entropy': spreadEntropy,
      };
}

/// v1.0.3 单方球员综合技战术效率与球种统计指标。
class PlayerTacticalMetrics {
  const PlayerTacticalMetrics({
    required this.side,
    this.shotCount = 0,
    this.avgPathDistancePerShot = 0.0,
    this.avgReactDisplacementPerShot = 0.0,
    this.maxSingleShotDistance = 0.0,
    this.displacementLeverage = 0.0,
    this.stepDirectness = 0.0,
    this.arrivalQuality = 0.0,
    this.efficiencyScore = 0.0,
    this.shotTypeCounts = const {},
    this.serveZoneCounts = const {},
    this.straightCount = 0,
    this.crossCourtCount = 0,
    this.attackLandingZones = LandingZoneStats.empty,
    this.peakLaunchSpeedKmh = 0.0,
    this.peakSpeedShotType,
    this.peakSpeedRallyId,
    this.peakSpeedFrame,
    this.avgLaunchSpeedKmh = 0.0,
    this.avgFlightSpeedKmh = 0.0,
    this.avgSpeedByShotType = const {},
    this.avgNetClearanceM = 0.0,
    this.avgApexHeightM = 0.0,
    this.maxApexHeightM = 0.0,
    this.avgSmashAngleDeg = 0.0,
  });

  final PlayerSide side;
  final int shotCount;

  /// 平均每拍真实累计跑动距离（米/拍）。
  final double avgPathDistancePerShot;

  /// 平均每拍接球直线净位移（米/拍）。
  final double avgReactDisplacementPerShot;

  /// 单拍最大跑动距离（米）。
  final double maxSingleShotDistance;

  /// 调动杠杆比（我跑 1m 迫使对手跑多少米）。
  final double displacementLeverage;

  /// 步法直达率 [0, 1]（赴球净位移 / 实际路径）。
  final double stepDirectness;

  /// 到位击球综合质量 [0, 1]（到位稳态 + 落点压迫度）。
  final double arrivalQuality;

  /// 综合移动击球效率分 [0, 100]。
  final double efficiencyScore;

  /// 8 类球种计数。
  final Map<ShotType, int> shotTypeCounts;

  /// 发球 1~5 号区计数（key: 1..5）。
  final Map<int, int> serveZoneCounts;

  final int straightCount;
  final int crossCourtCount;

  /// 该球员打向对方半场的九宫格落点占比。
  final LandingZoneStats attackLandingZones;

  /// v1.04 个人最高出球初速（km/h）。
  final double peakLaunchSpeedKmh;
  final ShotType? peakSpeedShotType;
  final int? peakSpeedRallyId;
  final int? peakSpeedFrame;

  /// v1.04 平均出球初速（km/h）与辅助飞行均速（km/h）。
  final double avgLaunchSpeedKmh;
  final double avgFlightSpeedKmh;

  /// v1.04 各球种平均出球初速（km/h）。
  final Map<ShotType, double> avgSpeedByShotType;

  /// v1.05 3D 轨迹平均过网净高 / 平均弧顶高度 / 最大弧顶高度 / 杀球平均下压角。
  final double avgNetClearanceM;
  final double avgApexHeightM;
  final double maxApexHeightM;
  final double avgSmashAngleDeg;

  int get totalClassifiedShots =>
      shotTypeCounts.values.fold(0, (a, b) => a + b);

  int get totalServes =>
      (shotTypeCounts[ShotType.serveShort] ?? 0) +
      (shotTypeCounts[ShotType.serveDeep] ?? 0);

  double get crossCourtRatio {
    final total = straightCount + crossCourtCount;
    return total > 0 ? crossCourtCount / total : 0.0;
  }

  static PlayerTacticalMetrics emptyFor(PlayerSide side) =>
      PlayerTacticalMetrics(side: side);

  Map<String, dynamic> toJson() => {
        'side': side.id,
        'shot_count': shotCount,
        'avg_path_distance_per_shot_m':
            double.parse(avgPathDistancePerShot.toStringAsFixed(2)),
        'avg_react_displacement_per_shot_m':
            double.parse(avgReactDisplacementPerShot.toStringAsFixed(2)),
        'max_single_shot_distance_m':
            double.parse(maxSingleShotDistance.toStringAsFixed(2)),
        'displacement_leverage':
            double.parse(displacementLeverage.toStringAsFixed(2)),
        'step_directness': double.parse(stepDirectness.toStringAsFixed(3)),
        'arrival_quality': double.parse(arrivalQuality.toStringAsFixed(3)),
        'efficiency_score': double.parse(efficiencyScore.toStringAsFixed(1)),
        'shot_type_counts': {
          for (final e in shotTypeCounts.entries) e.key.id: e.value,
        },
        'serve_zone_counts': {
          for (final e in serveZoneCounts.entries) 'zone_${e.key}': e.value,
        },
        'straight_count': straightCount,
        'cross_court_count': crossCourtCount,
        'attack_landing_zones': attackLandingZones.toJson(),
        'peak_launch_speed_kmh':
            double.parse(peakLaunchSpeedKmh.toStringAsFixed(1)),
        if (peakSpeedShotType != null)
          'peak_speed_shot_type': peakSpeedShotType!.id,
        if (peakSpeedRallyId != null) 'peak_speed_rally_id': peakSpeedRallyId,
        if (peakSpeedFrame != null) 'peak_speed_frame': peakSpeedFrame,
        'avg_launch_speed_kmh':
            double.parse(avgLaunchSpeedKmh.toStringAsFixed(1)),
        'avg_flight_speed_kmh':
            double.parse(avgFlightSpeedKmh.toStringAsFixed(1)),
        'avg_speed_by_shot_type': {
          for (final e in avgSpeedByShotType.entries)
            e.key.id: double.parse(e.value.toStringAsFixed(1)),
        },
        'avg_net_clearance_m':
            double.parse(avgNetClearanceM.toStringAsFixed(2)),
        'avg_apex_height_m':
            double.parse(avgApexHeightM.toStringAsFixed(2)),
        'max_apex_height_m':
            double.parse(maxApexHeightM.toStringAsFixed(2)),
        'avg_smash_angle_deg':
            double.parse(avgSmashAngleDeg.toStringAsFixed(1)),
      };
}

/// 整场或单回合的击球、落点、移动效率与球种综合统计结果（驱动 v1.0.2 ~ v1.0.5 全部技战术图表）。
class ShotAnalyticsSummary {
  const ShotAnalyticsSummary({
    this.hitEvents = const [],
    this.landingPoints = const [],
    this.trajectories = const [],
    this.movementSamples = const [],
    this.biomechanicsSamples = const [],
    this.upperHalfLandingZones = LandingZoneStats.empty,
    this.lowerHalfLandingZones = LandingZoneStats.empty,
    this.overallLandingZones = LandingZoneStats.empty,
    this.upperMetrics = const PlayerTacticalMetrics(side: PlayerSide.upper),
    this.lowerMetrics = const PlayerTacticalMetrics(side: PlayerSide.lower),
    this.upperBiomechanics =
        const PlayerBiomechanicsSummary(side: PlayerSide.upper),
    this.lowerBiomechanics =
        const PlayerBiomechanicsSummary(side: PlayerSide.lower),
  });

  final List<HitEvent> hitEvents;
  final List<LandingPoint> landingPoints;
  final List<ShuttleTrajectorySegment> trajectories;
  final List<ShotMovementSample> movementSamples;
  final List<StrokeBiomechanicsSample> biomechanicsSamples;

  /// 落入上半场（y < 6.7m）的九宫格占比统计。
  final LandingZoneStats upperHalfLandingZones;

  /// 落入下半场（y >= 6.7m）的九宫格占比统计。
  final LandingZoneStats lowerHalfLandingZones;

  /// 全场合并九宫格占比统计。
  final LandingZoneStats overallLandingZones;

  /// 上半场球员的移动距离、效率、球种与进攻落点统计。
  final PlayerTacticalMetrics upperMetrics;

  /// 下半场球员的移动距离、效率、球种与进攻落点统计。
  final PlayerTacticalMetrics lowerMetrics;

  /// 上半场球员动作生物力学体检汇总。
  final PlayerBiomechanicsSummary upperBiomechanics;

  /// 下半场球员动作生物力学体检汇总。
  final PlayerBiomechanicsSummary lowerBiomechanics;

  static const empty = ShotAnalyticsSummary();

  /// 从明细列表统一聚合出全部 v1.0.3 ~ v1.0.5 指标（供分析管线与按回合筛选复用）。
  factory ShotAnalyticsSummary.fromParts({
    required List<HitEvent> hitEvents,
    required List<LandingPoint> landingPoints,
    required List<ShuttleTrajectorySegment> trajectories,
    required List<ShotMovementSample> movementSamples,
    List<StrokeBiomechanicsSample> biomechanicsSamples = const [],
  }) {
    final upperHalfLandings =
        landingPoints.where((e) => e.targetHalf == PlayerSide.upper);
    final lowerHalfLandings =
        landingPoints.where((e) => e.targetHalf == PlayerSide.lower);

    return ShotAnalyticsSummary(
      hitEvents: List<HitEvent>.unmodifiable(hitEvents),
      landingPoints: List<LandingPoint>.unmodifiable(landingPoints),
      trajectories: List<ShuttleTrajectorySegment>.unmodifiable(trajectories),
      movementSamples: List<ShotMovementSample>.unmodifiable(movementSamples),
      biomechanicsSamples:
          List<StrokeBiomechanicsSample>.unmodifiable(biomechanicsSamples),
      upperHalfLandingZones: LandingZoneStats.fromLandings(upperHalfLandings),
      lowerHalfLandingZones: LandingZoneStats.fromLandings(lowerHalfLandings),
      overallLandingZones: LandingZoneStats.fromLandings(landingPoints),
      upperMetrics: _aggregatePlayerMetrics(
        side: PlayerSide.upper,
        movementSamples: movementSamples,
        trajectories: trajectories,
        landingPoints: landingPoints,
      ),
      lowerMetrics: _aggregatePlayerMetrics(
        side: PlayerSide.lower,
        movementSamples: movementSamples,
        trajectories: trajectories,
        landingPoints: landingPoints,
      ),
      upperBiomechanics: PlayerBiomechanicsSummary.fromSamples(
        PlayerSide.upper,
        biomechanicsSamples,
      ),
      lowerBiomechanics: PlayerBiomechanicsSummary.fromSamples(
        PlayerSide.lower,
        biomechanicsSamples,
      ),
    );
  }

  static PlayerTacticalMetrics _aggregatePlayerMetrics({
    required PlayerSide side,
    required List<ShotMovementSample> movementSamples,
    required List<ShuttleTrajectorySegment> trajectories,
    required List<LandingPoint> landingPoints,
  }) {
    final mySamples =
        movementSamples.where((s) => s.hitter == side).toList(growable: false);
    final myTrajs =
        trajectories.where((t) => t.hitter == side).toList(growable: false);
    final myAttackLandings = landingPoints.where(
      (lp) => lp.fromHitter == side || (lp.fromHitter == null && lp.targetHalf == side.opposite),
    );

    final shotCounts = <ShotType, int>{};
    final serveZones = <int, int>{};
    var straight = 0;
    var cross = 0;

    // v1.04 球速汇总变量
    var peakLaunch = 0.0;
    ShotType? peakShotType;
    int? peakRally;
    int? peakFrame;
    var sumLaunch = 0.0;
    var launchCnt = 0;
    var sumFlight = 0.0;
    var flightCnt = 0;
    final speedSumsByType = <ShotType, double>{};
    final speedCntsByType = <ShotType, int>{};
    var sumClearance = 0.0;
    var cntClearance = 0;
    var sumApex = 0.0;
    var cntApex = 0;
    var maxApex = 0.0;
    var sumSmashAngle = 0.0;
    var cntSmashAngle = 0;

    for (final t in myTrajs) {
      if (t.shotType != null) {
        shotCounts[t.shotType!] = (shotCounts[t.shotType!] ?? 0) + 1;
      }
      if (t.serveZone != null && t.serveZone! >= 1 && t.serveZone! <= 5) {
        serveZones[t.serveZone!] = (serveZones[t.serveZone!] ?? 0) + 1;
      }
      if (t.isCrossCourt) {
        cross++;
      } else {
        straight++;
      }

      final ls = t.estimatedLaunchSpeedKmh;
      if (ls != null && ls > 0 && t.speedConfidence >= 0.35) {
        sumLaunch += ls;
        launchCnt++;
        if (ls > peakLaunch) {
          peakLaunch = ls;
          peakShotType = t.shotType;
          peakRally = t.rallyId;
          peakFrame = t.startFrame;
        }
        if (t.shotType != null) {
          speedSumsByType[t.shotType!] =
              (speedSumsByType[t.shotType!] ?? 0.0) + ls;
          speedCntsByType[t.shotType!] =
              (speedCntsByType[t.shotType!] ?? 0) + 1;
        }
      }
      final fs = t.avgFlightSpeedKmh;
      if (fs != null && fs > 0) {
        sumFlight += fs;
        flightCnt++;
      }
      final t3d = t.trajectory3D;
      if (t3d != null) {
        if (t3d.netClearanceM != null) {
          sumClearance += t3d.netClearanceM!;
          cntClearance++;
        }
        if (t3d.apexHeightM > 0) {
          sumApex += t3d.apexHeightM;
          cntApex++;
          if (t3d.apexHeightM > maxApex) maxApex = t3d.apexHeightM;
        }
        if (t.shotType == ShotType.smash) {
          sumSmashAngle += t3d.launchElevationDeg;
          cntSmashAngle++;
        }
      }
    }

    final avgLaunch = launchCnt > 0 ? sumLaunch / launchCnt : 0.0;
    final avgFlight = flightCnt > 0 ? sumFlight / flightCnt : 0.0;
    final avgByType = <ShotType, double>{
      for (final e in speedSumsByType.entries)
        e.key: e.value / (speedCntsByType[e.key] ?? 1),
    };
    final avgClearance = cntClearance > 0 ? sumClearance / cntClearance : 0.0;
    final avgApex = cntApex > 0 ? sumApex / cntApex : 0.0;
    final avgSmashAngle =
        cntSmashAngle > 0 ? sumSmashAngle / cntSmashAngle : 0.0;

    if (mySamples.isEmpty) {
      return PlayerTacticalMetrics(
        side: side,
        shotCount: myTrajs.length,
        shotTypeCounts: Map<ShotType, int>.unmodifiable(shotCounts),
        serveZoneCounts: Map<int, int>.unmodifiable(serveZones),
        straightCount: straight,
        crossCourtCount: cross,
        attackLandingZones: LandingZoneStats.fromLandings(myAttackLandings),
        peakLaunchSpeedKmh: peakLaunch,
        peakSpeedShotType: peakShotType,
        peakSpeedRallyId: peakRally,
        peakSpeedFrame: peakFrame,
        avgLaunchSpeedKmh: avgLaunch,
        avgFlightSpeedKmh: avgFlight,
        avgSpeedByShotType: Map<ShotType, double>.unmodifiable(avgByType),
        avgNetClearanceM: avgClearance,
        avgApexHeightM: avgApex,
        maxApexHeightM: maxApex,
        avgSmashAngleDeg: avgSmashAngle,
      );
    }

    var sumSelfPath = 0.0;
    var sumReactDisp = 0.0;
    var reactCount = 0;
    var maxDist = 0.0;
    var sumLeverageSelf = 0.0;
    var sumLeverageOpp = 0.0;
    var sumDirectness = 0.0;
    var directnessCount = 0;
    var sumQuality = 0.0;

    for (final s in mySamples) {
      sumSelfPath += s.selfPathDistanceM;
      if (s.selfPathDistanceM > maxDist) maxDist = s.selfPathDistanceM;

      if (s.reactPathDistanceM > 0.05) {
        sumReactDisp += s.reactDisplacementM;
        reactCount++;
        final dir =
            (s.reactDisplacementM / math.max(s.reactPathDistanceM, s.reactDisplacementM))
                .clamp(0.0, 1.0);
        sumDirectness += dir;
        directnessCount++;
      }

      if (s.forcedOpponentDistanceM > 0.0) {
        sumLeverageOpp += s.forcedOpponentDistanceM;
        sumLeverageSelf += math.max(0.25, s.selfPathDistanceM);
      }

      final balance = math.exp(-s.arrivalSpeedMps / 3.5).clamp(0.0, 1.0);
      sumQuality += (balance * 0.55 + s.placementQuality * 0.45);
    }

    final n = mySamples.length;
    final avgPath = sumSelfPath / n;
    final avgReact = reactCount > 0 ? sumReactDisp / reactCount : avgPath;
    final leverage = sumLeverageSelf > 0.05
        ? (sumLeverageOpp / sumLeverageSelf).clamp(0.0, 4.0)
        : 1.0;
    final directness =
        directnessCount > 0 ? (sumDirectness / directnessCount) : 0.75;
    final quality = (sumQuality / n).clamp(0.0, 1.0);

    // 调动杠杆比平滑映射至 [0, 1]（leverage=1.0 对应 0.5，2.0 约 0.88，0.5 约 0.25）
    final normLeverage = (leverage / (leverage + 1.0)).clamp(0.0, 1.0);
    final score =
        (100.0 * (0.45 * normLeverage + 0.30 * directness + 0.25 * quality))
            .clamp(0.0, 100.0);

    return PlayerTacticalMetrics(
      side: side,
      shotCount: n,
      avgPathDistancePerShot: avgPath,
      avgReactDisplacementPerShot: avgReact,
      maxSingleShotDistance: maxDist,
      displacementLeverage: leverage,
      stepDirectness: directness,
      arrivalQuality: quality,
      efficiencyScore: score,
      shotTypeCounts: Map<ShotType, int>.unmodifiable(shotCounts),
      serveZoneCounts: Map<int, int>.unmodifiable(serveZones),
      straightCount: straight,
      crossCourtCount: cross,
      attackLandingZones: LandingZoneStats.fromLandings(myAttackLandings),
      peakLaunchSpeedKmh: peakLaunch,
      peakSpeedShotType: peakShotType,
      peakSpeedRallyId: peakRally,
      peakSpeedFrame: peakFrame,
      avgLaunchSpeedKmh: avgLaunch,
      avgFlightSpeedKmh: avgFlight,
      avgSpeedByShotType: Map<ShotType, double>.unmodifiable(avgByType),
      avgNetClearanceM: avgClearance,
      avgApexHeightM: avgApex,
      maxApexHeightM: maxApex,
      avgSmashAngleDeg: avgSmashAngle,
    );
  }

  /// v1.04 返回按出球初速降序排列的 Top 5 最快击球榜（过滤低置信度与网前轻球异常毛刺）。
  List<FastestShotEntry> get fastestShots {
    final entries = <FastestShotEntry>[];
    for (final t in trajectories) {
      final ls = t.estimatedLaunchSpeedKmh;
      if (ls == null || ls <= 0 || t.speedConfidence < 0.35) continue;
      if (t.shotType == ShotType.netShot && ls > 160.0) continue;
      if (t.hitter == null) continue;
      entries.add(FastestShotEntry(
        frame: t.startFrame,
        rallyId: t.rallyId,
        hitter: t.hitter!,
        shotType: t.shotType,
        launchSpeedKmh: ls,
        avgFlightSpeedKmh: t.avgFlightSpeedKmh,
        confidence: t.speedConfidence,
      ));
    }
    entries.sort((a, b) => b.launchSpeedKmh.compareTo(a.launchSpeedKmh));
    if (entries.length > 5) return List.unmodifiable(entries.sublist(0, 5));
    return List.unmodifiable(entries);
  }

  int get totalHits => hitEvents.length;
  int get upperHitCount =>
      hitEvents.where((e) => e.hitter == PlayerSide.upper).length;
  int get lowerHitCount =>
      hitEvents.where((e) => e.hitter == PlayerSide.lower).length;

  int get terminalLandingCount =>
      landingPoints.where((e) => e.isTerminalLanding).length;
  int get inCourtLandingCount =>
      landingPoints.where((e) => e.inDoublesCourt).length;
  int get outCourtLandingCount =>
      landingPoints.where((e) => !e.inDoublesCourt).length;

  double get inCourtRatio =>
      landingPoints.isEmpty ? 0.0 : inCourtLandingCount / landingPoints.length;

  /// 计算某半场击球点在前/中/后场的分布比例（0..1）。
  ({double front, double mid, double back}) hitZoneDistribution(
    PlayerSide side,
  ) {
    final subset = hitEvents.where((e) => e.hitter == side).toList();
    if (subset.isEmpty) return (front: 0.0, mid: 0.0, back: 0.0);

    var front = 0;
    var mid = 0;
    var back = 0;
    const netY = CourtConstants.netY;
    for (final e in subset) {
      final distFromNet = (e.hitCourtPosition.y - netY).abs();
      if (distFromNet < 2.3) {
        front++;
      } else if (distFromNet < 4.5) {
        mid++;
      } else {
        back++;
      }
    }
    final n = subset.length.toDouble();
    return (front: front / n, mid: mid / n, back: back / n);
  }

  /// 按回合编号筛选统计视图（`rallyId == null` 返回整场；同步重算全部 v1.0.3 指标）。
  ShotAnalyticsSummary filterByRally(int? rallyId) {
    if (rallyId == null) return this;
    return ShotAnalyticsSummary.fromParts(
      hitEvents:
          hitEvents.where((e) => e.rallyId == rallyId).toList(growable: false),
      landingPoints: landingPoints
          .where((e) => e.rallyId == rallyId)
          .toList(growable: false),
      trajectories: trajectories
          .where((e) => e.rallyId == rallyId)
          .toList(growable: false),
      movementSamples: movementSamples
          .where((e) => e.rallyId == rallyId)
          .toList(growable: false),
      biomechanicsSamples: biomechanicsSamples
          .where((e) => e.rallyId == rallyId)
          .toList(growable: false),
    );
  }

  /// v1.04 唯一真源：查询给定帧（及可选回合号）下当前应展示的最新有效击球初速拍段。
  /// - 保证标注视频、轨迹图层检查器与统计卡片 100% 同源一致；
  /// - 进入新回合但尚未出现该回合第一拍击球前返回 `null`（显示 `-- km/h`）。
  ShuttleTrajectorySegment? activeSpeedSegmentAtFrame(
    int frameIndex, {
    int? rallyId,
  }) {
    ShuttleTrajectorySegment? best;
    for (final seg in trajectories) {
      final ls = seg.estimatedLaunchSpeedKmh;
      if (ls == null || ls <= 0) continue;
      if (seg.startFrame > frameIndex) continue;
      if (rallyId != null && seg.rallyId != null && seg.rallyId != rallyId) {
        continue;
      }
      if (best == null || seg.startFrame >= best.startFrame) {
        best = seg;
      }
    }
    return best;
  }

  Map<String, dynamic> toJson() => {
        'summary': {
          'total_hits': totalHits,
          'upper_hits': upperHitCount,
          'lower_hits': lowerHitCount,
          'total_landings': landingPoints.length,
          'terminal_landings': terminalLandingCount,
          'in_court_landings': inCourtLandingCount,
          'out_court_landings': outCourtLandingCount,
          'overall_spread_entropy': overallLandingZones.spreadEntropy,
        },
        'landing_zones': {
          'overall': overallLandingZones.toJson(),
          'upper_half': upperHalfLandingZones.toJson(),
          'lower_half': lowerHalfLandingZones.toJson(),
        },
        'tactical_metrics': {
          'upper': upperMetrics.toJson(),
          'lower': lowerMetrics.toJson(),
        },
        'biomechanics': {
          'upper': upperBiomechanics.toJson(),
          'lower': lowerBiomechanics.toJson(),
          'samples':
              biomechanicsSamples.map((e) => e.toJson()).toList(growable: false),
        },
        'fastest_shots': fastestShots.map((e) => e.toJson()).toList(),
        'hit_events': hitEvents.map((e) => e.toJson()).toList(),
        'landing_points': landingPoints.map((e) => e.toJson()).toList(),
        'trajectories': trajectories.map((e) => e.toJson()).toList(),
      };
}
