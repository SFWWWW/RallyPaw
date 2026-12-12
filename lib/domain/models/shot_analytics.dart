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

/// 单拍羽毛球飞行轨迹段（投影到标准球场 2D 平面）。
class ShuttleTrajectorySegment {
  const ShuttleTrajectorySegment({
    required this.startFrame,
    required this.endFrame,
    required this.courtPoints,
    this.rallyId,
    this.hitter,
    this.landingPoint,
    this.isTerminal = false,
  });

  final int? rallyId;
  final int startFrame;
  final int endFrame;
  final PlayerSide? hitter;
  final List<Point2D> courtPoints;
  final Point2D? landingPoint;
  final bool isTerminal;

  Map<String, dynamic> toJson() => {
        if (rallyId != null) 'rally_id': rallyId,
        'start_frame': startFrame,
        'end_frame': endFrame,
        if (hitter != null) 'hitter': hitter!.id,
        'court_points':
            courtPoints.map((p) => p.toList(fractionDigits: 2)).toList(),
        'landing_point': landingPoint?.toList(fractionDigits: 2),
        'is_terminal': isTerminal,
      };
}

/// 整场或单回合的击球与落点综合统计结果（驱动 v1.02 三张技战术图表）。
class ShotAnalyticsSummary {
  const ShotAnalyticsSummary({
    this.hitEvents = const [],
    this.landingPoints = const [],
    this.trajectories = const [],
  });

  final List<HitEvent> hitEvents;
  final List<LandingPoint> landingPoints;
  final List<ShuttleTrajectorySegment> trajectories;

  static const empty = ShotAnalyticsSummary();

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

  /// 按回合编号筛选统计视图（`rallyId == null` 返回整场）。
  ShotAnalyticsSummary filterByRally(int? rallyId) {
    if (rallyId == null) return this;
    return ShotAnalyticsSummary(
      hitEvents:
          hitEvents.where((e) => e.rallyId == rallyId).toList(growable: false),
      landingPoints: landingPoints
          .where((e) => e.rallyId == rallyId)
          .toList(growable: false),
      trajectories: trajectories
          .where((e) => e.rallyId == rallyId)
          .toList(growable: false),
    );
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
        },
        'hit_events': hitEvents.map((e) => e.toJson()).toList(),
        'landing_points': landingPoints.map((e) => e.toJson()).toList(),
        'trajectories': trajectories.map((e) => e.toJson()).toList(),
      };
}
