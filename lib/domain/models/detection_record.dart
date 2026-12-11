import '../../core/constants/court_constants.dart';
import 'point2d.dart';

/// 单个球员在单帧中的检测记录（对应 detections.jsonl 中 players.upper / players.lower）。
class PlayerFrameRecord {
  const PlayerFrameRecord({
    this.image,
    this.court,
    this.speed,
    this.leftHand,
    this.rightHand,
  });

  final Point2D? image;
  final Point2D? court;
  final double? speed;
  final Point2D? leftHand;
  final Point2D? rightHand;

  static const empty = PlayerFrameRecord();

  Map<String, dynamic> toJson() => {
        'image': image?.toList(),
        'court': court?.toList(fractionDigits: 2),
        'speed': speed,
        'hands': {
          'left': leftHand?.toList(),
          'right': rightHand?.toList(),
        },
      };

  factory PlayerFrameRecord.fromJson(Map<String, dynamic> json) {
    final hands = (json['hands'] as Map<String, dynamic>?) ?? const {};
    return PlayerFrameRecord(
      image: json['image'] != null
          ? Point2D.fromList(json['image'] as List<dynamic>)
          : null,
      court: json['court'] != null
          ? Point2D.fromList(json['court'] as List<dynamic>)
          : null,
      speed: (json['speed'] as num?)?.toDouble(),
      leftHand: hands['left'] != null
          ? Point2D.fromList(hands['left'] as List<dynamic>)
          : null,
      rightHand: hands['right'] != null
          ? Point2D.fromList(hands['right'] as List<dynamic>)
          : null,
    );
  }
}

/// 逐帧检测记录（与 Python 版 detections.jsonl Schema 1.0 完全一致）。
class DetectionRecord {
  const DetectionRecord({
    this.schemaVersion = CourtConstants.schemaVersion,
    required this.frame,
    required this.timeSec,
    required this.detectFrame,
    required this.upperPlayer,
    required this.lowerPlayer,
    this.shuttlecockImage,
    this.rallyId,
  });

  final String schemaVersion;
  final int frame;
  final double? timeSec;
  final int detectFrame;
  final PlayerFrameRecord upperPlayer;
  final PlayerFrameRecord lowerPlayer;
  final Point2D? shuttlecockImage;

  /// 可选回合编号（保持向后兼容，不破坏 Python PlayerPositionVisualizer 解析）。
  final int? rallyId;

  Map<String, dynamic> toJson() => {
        'schema_version': schemaVersion,
        'frame': frame,
        'time_sec':
            timeSec != null ? double.parse(timeSec!.toStringAsFixed(6)) : null,
        'detect_frame': detectFrame,
        if (rallyId != null) 'rally_id': rallyId,
        'players': {
          'upper': upperPlayer.toJson(),
          'lower': lowerPlayer.toJson(),
        },
        'shuttlecock': {
          'image': shuttlecockImage?.toList(),
        },
      };

  factory DetectionRecord.fromJson(Map<String, dynamic> json) {
    final players = (json['players'] as Map<String, dynamic>?) ?? const {};
    final shuttle = (json['shuttlecock'] as Map<String, dynamic>?) ?? const {};
    return DetectionRecord(
      schemaVersion:
          (json['schema_version'] as String?) ?? CourtConstants.schemaVersion,
      frame: (json['frame'] as num).toInt(),
      timeSec: (json['time_sec'] as num?)?.toDouble(),
      detectFrame: (json['detect_frame'] as num?)?.toInt() ?? 0,
      rallyId: (json['rally_id'] as num?)?.toInt(),
      upperPlayer: players['upper'] != null
          ? PlayerFrameRecord.fromJson(
              players['upper'] as Map<String, dynamic>,
            )
          : PlayerFrameRecord.empty,
      lowerPlayer: players['lower'] != null
          ? PlayerFrameRecord.fromJson(
              players['lower'] as Map<String, dynamic>,
            )
          : PlayerFrameRecord.empty,
      shuttlecockImage: shuttle['image'] != null
          ? Point2D.fromList(shuttle['image'] as List<dynamic>)
          : null,
    );
  }
}

/// 单个球员的实时与累计运动学统计快照。
class PlayerMovementStats {
  const PlayerMovementStats({
    this.currentSpeed = 0.0,
    this.rallyAvgSpeed = 0.0,
    this.rallyMaxSpeed = 0.0,
    this.rallyDistance = 0.0,
    this.matchAvgSpeed = 0.0,
    this.matchMaxSpeed = 0.0,
    this.matchDistance = 0.0,
    this.positionCount = 0,
  });

  final double currentSpeed;
  final double rallyAvgSpeed;
  final double rallyMaxSpeed;
  final double rallyDistance;
  final double matchAvgSpeed;
  final double matchMaxSpeed;
  final double matchDistance;
  final int positionCount;

  static const empty = PlayerMovementStats();

  Map<String, dynamic> toJson() => {
        'current_speed': currentSpeed,
        'rally_avg_speed': rallyAvgSpeed,
        'rally_max_speed': rallyMaxSpeed,
        'rally_distance': rallyDistance,
        'match_avg_speed': matchAvgSpeed,
        'match_max_speed': matchMaxSpeed,
        'match_distance': matchDistance,
        'position_count': positionCount,
      };
}

/// 上下半场汇总运动统计。
class MatchMovementSnapshot {
  const MatchMovementSnapshot({
    this.upper = PlayerMovementStats.empty,
    this.lower = PlayerMovementStats.empty,
    this.rallyCount = 0,
  });

  final PlayerMovementStats upper;
  final PlayerMovementStats lower;
  final int rallyCount;

  static const empty = MatchMovementSnapshot();
}

/// 单个有效回合的片段区间与运动统计。
class RallySegmentStats {
  const RallySegmentStats({
    required this.rallyId,
    required this.startFrame,
    required this.endFrame,
    required this.upperDistance,
    required this.upperAvgSpeed,
    required this.upperMaxSpeed,
    required this.lowerDistance,
    required this.lowerAvgSpeed,
    required this.lowerMaxSpeed,
  });

  final int rallyId;
  final int startFrame;
  final int endFrame;
  final double upperDistance;
  final double upperAvgSpeed;
  final double upperMaxSpeed;
  final double lowerDistance;
  final double lowerAvgSpeed;
  final double lowerMaxSpeed;

  int get frameCount => endFrame - startFrame + 1;
}
