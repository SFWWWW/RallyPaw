import '../models/frame_data.dart';

/// 帧数据流统一抽象：
/// - 离线视频文件分析实现：[VideoFileStreamSource]
/// - 未来实时相机 / 推流分析实现：[RealtimeCameraStreamSource]
abstract class FrameStreamSource {
  Future<void> initialize();

  /// 产出连续视频帧流；消费者支持暂停/恢复/取消。
  Stream<FrameData> get frameStream;

  Future<void> pause();
  Future<void> resume();
  Future<void> cancel();
  Future<void> dispose();

  /// 离线视频返回总帧数；实时相机流返回 null。
  int? get totalFrames;

  double get fps;
  int get width;
  int get height;
  bool get isRealtime;
  String get sourceLabel;
}
