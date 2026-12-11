import 'point2d.dart';

/// COCO 17 关键点中的单个关键点。
class Keypoint {
  const Keypoint({
    required this.x,
    required this.y,
    required this.score,
  });

  final double x;
  final double y;
  final double score;

  bool get isValid => x > 1.0 && y > 1.0;

  Point2D get point => Point2D(x, y);

  Keypoint offset(double dx, double dy) =>
      isValid ? Keypoint(x: x + dx, y: y + dy, score: score) : this;
}

/// 单个人体的 17 关键点姿态检测结果（坐标已换算到原始全图空间）。
class PlayerPose {
  const PlayerPose({
    required this.keypoints,
    required this.score,
    this.bbox,
  });

  /// 长度为 17 的 COCO 关键点列表：
  /// 9: 左腕, 10: 右腕, 15: 左踝, 16: 右踝
  final List<Keypoint> keypoints;
  final double score;
  final Rect2D? bbox;

  /// 计算球员足部中心点（与 PlayerPoseVisualizer 一致：双踝中点 + 10px 下移）。
  Point2D? get footCentroid {
    if (keypoints.length < 17) return null;
    final lf = keypoints[15];
    final rf = keypoints[16];
    if (!lf.isValid || !rf.isValid) return null;
    return Point2D((lf.x + rf.x) / 2.0, (lf.y + rf.y) / 2.0 + 10.0);
  }

  Point2D? get leftHand {
    if (keypoints.length < 10) return null;
    final lh = keypoints[9];
    return lh.isValid ? Point2D(lh.x, lh.y) : null;
  }

  Point2D? get rightHand {
    if (keypoints.length < 11) return null;
    final rh = keypoints[10];
    return rh.isValid ? Point2D(rh.x, rh.y) : null;
  }
}

/// 单帧姿态推理输出。
class PoseDetectionResult {
  const PoseDetectionResult({
    required this.poses,
    required this.inferenceTimeMs,
    this.backendName = 'onnx',
  });

  final List<PlayerPose> poses;
  final double inferenceTimeMs;
  final String backendName;

  static const empty = PoseDetectionResult(poses: [], inferenceTimeMs: 0);
}
