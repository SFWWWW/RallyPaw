import '../models/analysis_history.dart';
import '../models/frame_data.dart';

/// 视频元信息。
class VideoMetadataInfo {
  const VideoMetadataInfo({
    required this.path,
    required this.width,
    required this.height,
    required this.fps,
    required this.totalFrames,
    required this.durationSec,
    required this.hasAudio,
  });

  final String path;
  final int width;
  final int height;
  final double fps;
  final int totalFrames;
  final double durationSec;
  final bool hasAudio;
}

/// 媒体处理器接口（视频探测、单帧提取、H.264 编码与音轨合流）。
abstract class MediaProcessor {
  Future<VideoMetadataInfo> probeVideo(String videoPath);

  /// 提取视频指定时间点（秒）的单帧，用于模板帧滑动预览与球场标注。
  Future<FrameImage> extractFrameAt(String videoPath, double timeSec);

  /// 将分析后的标注帧目录/流封装为 H.264 (yuv420p + faststart) MP4，可选保留原音轨。
  Future<String> encodeAnnotatedVideo({
    required String framesPattern,
    required double fps,
    required String outputPath,
    String? audioSourcePath,
  });
}

/// 分析历史仓储接口（移动端 SQLite，桌面/测试可平滑切换 JSON 持久化）。
abstract class HistoryRepository {
  Future<List<AnalysisHistoryItem>> getAll();
  Future<void> upsert(AnalysisHistoryItem item);
  Future<void> deleteById(String id);
  Future<void> clearAll();
}
