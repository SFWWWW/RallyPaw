import 'dart:collection';
import 'dart:math' as math;

import '../../core/constants/court_constants.dart';
import '../models/ball_models.dart';
import '../models/point2d.dart';

/// 羽毛球检测候选过滤与轨迹追踪器（1:1 移植 badminton_analysis/detection/shuttlecock.py）。
class ShuttlecockTracker {
  ShuttlecockTracker({
    this.trajectoryLength = CourtConstants.shuttleTrajectoryLength,
    this.maxJumpPixels = CourtConstants.shuttleMaxJumpPx,
    this.predictionGatePixels = CourtConstants.shuttlePredictionGatePx,
    this.maxMissingFrames = CourtConstants.shuttleMaxMissingFrames,
    this.roiPaddingRatio = CourtConstants.shuttleRoiPaddingRatio,
    this.maxBoxAreaRatio = CourtConstants.shuttleMaxBoxAreaRatio,
    this.maxAspectRatio = CourtConstants.shuttleMaxAspectRatio,
  });

  final int trajectoryLength;
  final double maxJumpPixels;
  final double predictionGatePixels;
  final int maxMissingFrames;
  final double roiPaddingRatio;
  final double maxBoxAreaRatio;
  final double maxAspectRatio;

  final Queue<Point2D> _trajectory = Queue<Point2D>();
  Point2D? _lastValidPosition;
  BallCandidate? _lastCandidate;
  ShuttlecockDetectionState _lastDetection = ShuttlecockDetectionState.empty;
  int _missingFrames = 0;

  List<Point2D> get trajectory => List<Point2D>.unmodifiable(_trajectory);
  Point2D? get lastValidPosition => _lastValidPosition;
  BallCandidate? get lastCandidate => _lastCandidate;
  ShuttlecockDetectionState get lastDetection => _lastDetection;

  /// 根据面积比、宽高比与球场 ROI 扩展范围过滤候选框，并结合速度预测打分择优。
  BallCandidate? selectBestCandidate(
    List<BallCandidate> rawCandidates, {
    Rect2D? roi,
  }) {
    final valid = <BallCandidate>[];
    for (final c in rawCandidates) {
      if (c.width <= 0 || c.height <= 0) continue;
      if (c.areaRatio > maxBoxAreaRatio || c.aspectRatio > maxAspectRatio) {
        continue;
      }
      if (!isPointInRoi(c.point, roi)) continue;
      valid.add(c);
    }

    BallCandidate? selected;
    if (valid.isNotEmpty) {
      if (_trajectory.isEmpty) {
        selected = valid.reduce(
          (a, b) => a.confidence >= b.confidence ? a : b,
        );
      } else {
        final predicted = _predictNextPosition();
        double score(BallCandidate c) {
          final dist = c.point.distanceTo(predicted);
          final sizePenalty = c.areaRatio * 4000.0;
          return c.confidence * 1000.0 - dist * 1.4 - sizePenalty;
        }

        selected = valid.reduce((a, b) => score(a) >= score(b) ? a : b);
      }
    }

    _lastCandidate = selected;
    _lastDetection = ShuttlecockDetectionState(
      visible: selected != null,
      accepted: false,
      image: selected?.point,
      confidence: selected?.confidence,
      candidateCount: valid.length,
    );
    return selected;
  }

  /// 对选中候选点执行速度门控离群值过滤，并更新最近 30 帧轨迹。
  Point2D? updateTrajectory(Point2D? ballPosition, {Rect2D? roi}) {
    if (ballPosition == null ||
        (ballPosition.x == 0 && ballPosition.y == 0)) {
      _recordMissing();
      _markRejected();
      return null;
    }

    if (!isPointInRoi(ballPosition, roi) || _isOutlier(ballPosition)) {
      _recordMissing();
      _markRejected();
      return null;
    }

    _appendValidPoint(ballPosition);
    _lastDetection = ShuttlecockDetectionState(
      visible: _lastDetection.visible || true,
      accepted: true,
      image: ballPosition,
      confidence: _lastDetection.confidence,
      candidateCount: _lastDetection.candidateCount,
    );
    return ballPosition;
  }

  /// 一步完成筛选 + 门控更新（便捷调用）。
  Point2D? processCandidates(
    List<BallCandidate> rawCandidates, {
    Rect2D? roi,
  }) {
    final selected = selectBestCandidate(rawCandidates, roi: roi);
    return updateTrajectory(selected?.point, roi: roi);
  }

  bool isPointInRoi(Point2D point, Rect2D? roi) {
    if (roi == null) return true;
    final padding =
        (math.max(roi.width, roi.height) * roiPaddingRatio).floorToDouble();
    return roi.contains(point, padding: padding);
  }

  bool _isOutlier(Point2D point) {
    if (_trajectory.isEmpty) return false;
    final strictGate = _missingFrames <= maxMissingFrames;
    if (!strictGate) return false;

    final lastPoint = _trajectory.last;
    if (point.distanceTo(lastPoint) > maxJumpPixels) return true;

    final predicted = _predictNextPosition();
    if (point.distanceTo(predicted) > predictionGatePixels) return true;

    return false;
  }

  Point2D _predictNextPosition() {
    if (_trajectory.length < 2) return _trajectory.last;
    final list = _trajectory.toList(growable: false);
    final prev = list[list.length - 2];
    final last = list[list.length - 1];
    return Point2D(
      last.x + (last.x - prev.x),
      last.y + (last.y - prev.y),
    );
  }

  void _appendValidPoint(Point2D point) {
    if (_trajectory.length >= trajectoryLength) {
      _trajectory.removeFirst();
    }
    _trajectory.addLast(point);
    _lastValidPosition = point;
    _missingFrames = 0;
  }

  void _recordMissing() {
    _missingFrames++;
    if (_missingFrames > maxMissingFrames) {
      _lastValidPosition = null;
      _trajectory.clear();
    }
  }

  void _markRejected() {
    _lastDetection = ShuttlecockDetectionState(
      visible: _lastDetection.visible,
      accepted: false,
      image: null,
      confidence: _lastDetection.confidence,
      candidateCount: _lastDetection.candidateCount,
    );
  }

  void clearTrajectory() {
    _trajectory.clear();
    _lastValidPosition = null;
    _lastCandidate = null;
    _lastDetection = ShuttlecockDetectionState.empty;
    _missingFrames = 0;
  }
}
