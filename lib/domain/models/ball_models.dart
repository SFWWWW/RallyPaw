import 'point2d.dart';

/// 羽毛球单帧检测候选框。
class BallCandidate {
  const BallCandidate({
    required this.point,
    required this.confidence,
    required this.width,
    required this.height,
    required this.areaRatio,
    required this.aspectRatio,
  });

  final Point2D point;
  final double confidence;
  final double width;
  final double height;
  final double areaRatio;
  final double aspectRatio;
}

/// 羽毛球单帧检测与门控接受状态。
class ShuttlecockDetectionState {
  const ShuttlecockDetectionState({
    required this.visible,
    required this.accepted,
    required this.image,
    required this.confidence,
    required this.candidateCount,
  });

  final bool visible;
  final bool accepted;
  final Point2D? image;
  final double? confidence;
  final int candidateCount;

  static const empty = ShuttlecockDetectionState(
    visible: false,
    accepted: false,
    image: null,
    confidence: null,
    candidateCount: 0,
  );
}
