import '../models/ball_models.dart';
import '../models/court_models.dart';
import '../models/frame_data.dart';
import '../models/point2d.dart';
import '../models/pose_models.dart';

/// 球员姿态检测器接口（支持 YOLO26-Pose / YOLO11-Pose / RTMPose / RTMO）。
abstract class PoseDetector {
  String get name;
  Future<void> initialize();
  Future<PoseDetectionResult> detect(
    FrameImage image, {
    Rect2D? roi,
    double confThreshold = 0.5,
  });
  Future<void> dispose();
}

/// 羽毛球检测器接口（支持 YOLO11-Ball 及未来 TrackNet 多帧模型）。
abstract class BallDetector {
  String get name;
  Future<void> initialize();
  Future<List<BallCandidate>> detect(
    FrameImage image, {
    Rect2D? roi,
    double confThreshold = 0.18,
  });
  Future<void> dispose();
}

/// 球场自动检测器接口。
abstract class CourtDetector {
  Future<CourtDetectionResult> detectCourt(FrameImage templateImage);
}
