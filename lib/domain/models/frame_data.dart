import 'dart:typed_data';

/// 像素格式枚举（同时兼容离线视频解码 RGB 与相机实时 YUV/BGRA 流）。
enum FramePixelFormat {
  rgb888,
  rgba8888,
  bgr888,
  grayscale,
}

/// 单帧图像内存载体（零拷贝传递至预处理与算法层）。
class FrameImage {
  const FrameImage({
    required this.width,
    required this.height,
    required this.bytes,
    this.format = FramePixelFormat.rgb888,
  });

  final int width;
  final int height;
  final Uint8List bytes;
  final FramePixelFormat format;

  int get channels {
    switch (format) {
      case FramePixelFormat.rgb888:
      case FramePixelFormat.bgr888:
        return 3;
      case FramePixelFormat.rgba8888:
        return 4;
      case FramePixelFormat.grayscale:
        return 1;
    }
  }
}

/// 统一的帧数据包：离线视频源与未来实时相机流均产出该结构。
class FrameData {
  const FrameData({
    required this.frameIndex,
    required this.timestampSec,
    required this.image,
    this.isRealtime = false,
    this.precomputedMatchScore,
  });

  /// 从 1 开始递增的帧号（与 Python 版 frame_count 对齐）。
  final int frameIndex;
  final double timestampSec;
  final FrameImage image;
  final bool isRealtime;

  /// 可选：原生解码层已预计算的球场模板 NCC 匹配分（零拷贝加速路径）。
  final double? precomputedMatchScore;
}
