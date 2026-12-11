/// 实时带标注视频流式编码器接口（Android 使用 MediaCodec+Canvas 硬件编码，
/// 未来 iOS 可无缝对接 AVAssetWriter + CoreGraphics 实现）。
abstract class AnnotatedVideoWriter {
  Future<void> start({
    required String outputPath,
    required int width,
    required int height,
    required double fps,
    String? audioSourcePath,
  });

  Future<void> writeCurrentFrame({
    required double timestampSec,
    required Map<String, dynamic> overlay,
  });

  Future<String?> finish();
}
