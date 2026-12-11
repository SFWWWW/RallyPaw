import 'dart:collection';
import 'dart:math' as math;

import '../../core/constants/court_constants.dart';
import '../models/detection_record.dart';
import '../models/point2d.dart';
import '../models/pose_models.dart';
import 'court_mapper.dart';

class _AccumulatorStats {
  double totalDistance = 0.0;
  double maxSpeed = 0.0;
  int totalFrames = 0;
}

/// 球员位置追踪与运动学统计器（1:1 移植 badminton_analysis/tracking/player.py & player_pose.py）。
class PlayerTracker {
  PlayerTracker({
    required this.courtMapper,
    int? thresholdY,
    this.historySize = 50,
    this.fps = 30.0,
    this.courtFilterMargin = CourtConstants.playerCourtFilterMargin,
  })  : thresholdY = thresholdY ?? courtMapper.midHeight,
        maxFrameDistance = CourtConstants.maxHumanSpeed / (fps > 0 ? fps : 30.0);

  final CourtMapper courtMapper;
  final int thresholdY;
  final int historySize;
  final double fps;
  final double courtFilterMargin;
  final double maxFrameDistance;

  final Map<String, Point2D?> _players = {'upper': null, 'lower': null};
  final Map<String, Queue<Point2D>> _imageHistory = {
    'upper': Queue<Point2D>(),
    'lower': Queue<Point2D>(),
  };
  final Map<String, Queue<Point2D>> _courtHistory = {
    'upper': Queue<Point2D>(),
    'lower': Queue<Point2D>(),
  };
  final Map<String, _AccumulatorStats> _matchStats = {
    'upper': _AccumulatorStats(),
    'lower': _AccumulatorStats(),
  };
  final Map<String, _AccumulatorStats> _rallyStats = {
    'upper': _AccumulatorStats(),
    'lower': _AccumulatorStats(),
  };
  final Map<String, double> _currentSpeed = {'upper': 0.0, 'lower': 0.0};

  Point2D? get upperPlayerImage => _players['upper'];
  Point2D? get lowerPlayerImage => _players['lower'];

  List<Point2D> imageTrajectory(String region) =>
      List<Point2D>.unmodifiable(_imageHistory[region] ?? const []);

  List<Point2D> courtTrajectory(String region) =>
      List<Point2D>.unmodifiable(_courtHistory[region] ?? const []);

  /// 过滤非场内人员（观众/裁判），保留场内合法球员姿态（外扩容差 0.75m）。
  List<PlayerPose> filterOnCourtPoses(List<PlayerPose> poses) {
    final valid = <PlayerPose>[];
    for (final pose in poses) {
      final foot = pose.footCentroid;
      if (foot == null) continue;
      if (courtMapper.isImagePointOnCourt(foot, margin: courtFilterMargin)) {
        valid.add(pose);
      }
    }
    return valid;
  }

  /// 更新单帧球员位置并生成符合 Schema 1.0 的逐帧检测记录。
  DetectionRecord update({
    required int frameIndex,
    required int detectFrameCount,
    required List<PlayerPose> onCourtPoses,
    Point2D? ballImagePosition,
    int? rallyId,
  }) {
    for (final region in const ['upper', 'lower']) {
      if (_players[region] != null) {
        _matchStats[region]!.totalFrames++;
        _rallyStats[region]!.totalFrames++;
      }
    }

    // 上下半场分区（优先依据球场坐标 y < 6.7m，与像素中线 thresholdY 一致）
    final upperCandidates = <PlayerPose>[];
    final lowerCandidates = <PlayerPose>[];

    for (final pose in onCourtPoses) {
      final foot = pose.footCentroid;
      if (foot == null) continue;
      if (foot.y < thresholdY) {
        upperCandidates.add(pose);
      } else {
        lowerCandidates.add(pose);
      }
    }

    // 上半场多人时取 Y 最大（最靠近网前/最像场上运动员，与 Python sort(key=-y)[0] 一致）
    if (upperCandidates.length > 1) {
      upperCandidates
          .sort((a, b) => b.footCentroid!.y.compareTo(a.footCentroid!.y));
    }
    // 下半场多人时取最靠近场地中心的有效球员
    if (lowerCandidates.length > 1) {
      lowerCandidates.sort((a, b) {
        final ca = courtMapper.imageToCourt(a.footCentroid!, roundTo2Decimals: false);
        final cb = courtMapper.imageToCourt(b.footCentroid!, roundTo2Decimals: false);
        final da = (ca.x - CourtConstants.courtWidth / 2.0).abs();
        final db = (cb.x - CourtConstants.courtWidth / 2.0).abs();
        return da.compareTo(db);
      });
    }

    var upperRecord = PlayerFrameRecord.empty;
    var lowerRecord = PlayerFrameRecord.empty;

    if (upperCandidates.isNotEmpty) {
      upperRecord = _updateRegion('upper', upperCandidates.first);
    }
    if (lowerCandidates.isNotEmpty) {
      lowerRecord = _updateRegion('lower', lowerCandidates.first);
    }

    return DetectionRecord(
      schemaVersion: CourtConstants.schemaVersion,
      frame: frameIndex,
      timeSec: fps > 0 ? frameIndex / fps : null,
      detectFrame: detectFrameCount,
      rallyId: rallyId,
      upperPlayer: upperRecord,
      lowerPlayer: lowerRecord,
      shuttlecockImage: ballImagePosition,
    );
  }

  PlayerFrameRecord _updateRegion(String region, PlayerPose pose) {
    final foot = pose.footCentroid!;
    _players[region] = foot;
    _pushLimited(_imageHistory[region]!, foot);

    final courtPos = courtMapper.imageToCourt(foot, roundTo2Decimals: true);
    _pushLimited(_courtHistory[region]!, courtPos);

    return PlayerFrameRecord(
      image: foot,
      court: courtPos,
      speed: _currentSpeed[region],
      leftHand: pose.leftHand,
      rightHand: pose.rightHand,
    );
  }

  void _pushLimited(Queue<Point2D> queue, Point2D value) {
    if (queue.length >= historySize) {
      queue.removeFirst();
    }
    queue.addLast(value);
  }

  void startNewRally() {
    for (final region in const ['upper', 'lower']) {
      _rallyStats[region]!.totalDistance = 0.0;
      _rallyStats[region]!.maxSpeed = 0.0;
      _rallyStats[region]!.totalFrames = 0;
    }
  }

  /// 计算当前半秒窗口速度、回合统计和整场比赛统计（1:1 移植 get_player_movement_stats）。
  MatchMovementSnapshot computeMovementStats({int rallyCount = 0}) {
    final upper = _computeRegionStats('upper');
    final lower = _computeRegionStats('lower');
    return MatchMovementSnapshot(
      upper: upper,
      lower: lower,
      rallyCount: rallyCount,
    );
  }

  PlayerMovementStats _computeRegionStats(String region) {
    final history = _courtHistory[region]!.toList(growable: false);
    if (history.length < 2) {
      return PlayerMovementStats(positionCount: history.length);
    }

    final currentTime = history.length - 1;
    final windowStart = math.max(0, currentTime - (fps / 2.0).floor());
    const sampleInterval = CourtConstants.speedSampleInterval;

    final samplePoints = <int>[];
    if (currentTime - windowStart < sampleInterval) {
      samplePoints.addAll([windowStart, currentTime]);
    } else {
      for (var i = windowStart; i <= currentTime; i += sampleInterval) {
        samplePoints.add(i);
      }
      if (samplePoints.last != currentTime) {
        samplePoints.add(currentTime);
      }
    }

    var halfSecDist = 0.0;
    var validIntervals = 0;
    var actualTimeSpan = 0.0;

    for (var i = 0; i < samplePoints.length - 1; i++) {
      final idx1 = samplePoints[i];
      final idx2 = samplePoints[i + 1];
      final dist = history[idx1].distanceTo(history[idx2]);
      final timeSpan = (idx2 - idx1) / fps;
      final maxPossible = maxFrameDistance * (idx2 - idx1);

      if (dist > CourtConstants.minMovementThreshold && dist < maxPossible) {
        halfSecDist += dist;
        validIntervals++;
        actualTimeSpan += timeSpan;
      }
    }

    var currentSpeed = 0.0;
    if (validIntervals > 0 && actualTimeSpan > 0) {
      currentSpeed = halfSecDist / actualTimeSpan;
      _accumulateStats(region, halfSecDist, currentSpeed);
    }
    currentSpeed = math.min(currentSpeed, CourtConstants.maxHumanSpeed);

    final rally = _rallyStats[region]!;
    final rallyAvg = (rally.totalFrames > 1 && fps > 0)
        ? rally.totalDistance / (rally.totalFrames / fps)
        : 0.0;

    final match = _matchStats[region]!;
    final matchAvg = (match.totalFrames > 1 && fps > 0)
        ? match.totalDistance / (match.totalFrames / fps)
        : 0.0;

    return PlayerMovementStats(
      currentSpeed: _round2(currentSpeed),
      rallyAvgSpeed: _round2(rallyAvg),
      rallyMaxSpeed: _round2(rally.maxSpeed),
      rallyDistance: _round2(rally.totalDistance),
      matchAvgSpeed: _round2(matchAvg),
      matchMaxSpeed: _round2(match.maxSpeed),
      matchDistance: _round2(match.totalDistance),
      positionCount: history.length,
    );
  }

  void _accumulateStats(String region, double distance, double speed) {
    final capped = _round2(math.min(speed, CourtConstants.maxHumanSpeed));
    _rallyStats[region]!.totalDistance += distance;
    _rallyStats[region]!.maxSpeed =
        math.max(_rallyStats[region]!.maxSpeed, capped);

    _matchStats[region]!.totalDistance += distance;
    _matchStats[region]!.maxSpeed =
        math.max(_matchStats[region]!.maxSpeed, capped);

    _currentSpeed[region] = capped;
  }

  static double _round2(double value) => (value * 100.0).round() / 100.0;
}
