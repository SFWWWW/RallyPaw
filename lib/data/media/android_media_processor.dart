import 'dart:async';

import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../../domain/interfaces/annotated_video_writer.dart';
import '../../domain/interfaces/frame_stream_source.dart';
import '../../domain/interfaces/media_and_history.dart';
import '../../domain/models/frame_data.dart';
import 'ffmpeg_media_processor.dart';

/// Android 原生媒体处理器：
/// - 探测与单帧滑块预览使用 `MediaMetadataRetriever` + `MediaExtractor`
/// - 逐帧分析使用 [AndroidVideoFileStreamSource] 驱动的 `MediaCodec` 顺序硬件解码器
class AndroidMediaProcessor implements MediaProcessor {
  static const MethodChannel _channel =
      MethodChannel('com.goodbadminton/native_media');

  @override
  Future<VideoMetadataInfo> probeVideo(String videoPath) async {
    final map = await _channel.invokeMapMethod<String, dynamic>(
      'probeVideo',
      {'videoPath': videoPath},
    );
    if (map == null) {
      throw StateError('Android probeVideo returned null for $videoPath');
    }
    return VideoMetadataInfo(
      path: videoPath,
      width: (map['width'] as num).toInt(),
      height: (map['height'] as num).toInt(),
      fps: (map['fps'] as num).toDouble(),
      totalFrames: (map['totalFrames'] as num).toInt(),
      durationSec: (map['durationSec'] as num).toDouble(),
      hasAudio: (map['hasAudio'] as bool?) ?? false,
    );
  }

  @override
  Future<FrameImage> extractFrameAt(String videoPath, double timeSec) async {
    final map = await _channel.invokeMapMethod<String, dynamic>(
      'extractFramePng',
      {
        'videoPath': videoPath,
        'timeUs': (timeSec * 1e6).round(),
        'maxSide': 1280,
      },
    );
    if (map == null || map['pngBytes'] == null) {
      throw StateError('Unable to extract frame at ${timeSec}s from $videoPath');
    }
    final pngBytes = map['pngBytes'] as Uint8List;
    final decoded = img.decodePng(pngBytes);
    if (decoded == null) {
      throw StateError('Failed to decode native PNG frame');
    }
    return FfmpegMediaProcessor.imageToFrameImage(decoded);
  }

  Future<Map<String, dynamic>> openSequentialDecoder({
    required String videoPath,
    int maxSide = 640,
    int frameStep = 1,
  }) async {
    final map = await _channel.invokeMapMethod<String, dynamic>(
      'openSequentialDecoder',
      {
        'videoPath': videoPath,
        'maxSide': maxSide,
        'frameStep': frameStep,
      },
    );
    if (map == null) {
      throw StateError('openSequentialDecoder returned null');
    }
    return map;
  }

  Future<void> setTemplateRgb(FrameImage template) async {
    await _channel.invokeMethod<bool>(
      'setTemplateRgb',
      {
        'width': template.width,
        'height': template.height,
        'rgbBytes': template.bytes,
      },
    );
  }

  Future<Map<String, dynamic>?> readNextFrame({bool includeRgb = false}) async {
    return _channel.invokeMapMethod<String, dynamic>(
      'readNextFrame',
      {'includeRgb': includeRgb},
    );
  }

  Future<void> closeSequentialDecoder() async {
    try {
      await _channel.invokeMethod<bool>('closeSequentialDecoder');
    } catch (_) {}
  }

  /// 将生成的 MP4 / PNG 保存到手机公共相册目录（/sdcard/Movies|Pictures/GoodBadminton/）并刷新相册。
  Future<String> saveToPublicGallery(
    String srcPath, {
    required bool isVideo,
  }) async {
    final saved = await _channel.invokeMethod<String>(
      'saveToPublicGallery',
      {'srcPath': srcPath, 'isVideo': isVideo},
    );
    if (saved == null) {
      throw StateError('Failed to save $srcPath to gallery');
    }
    return saved;
  }

  @override
  Future<String> encodeAnnotatedVideo({
    required String framesPattern,
    required double fps,
    required String outputPath,
    String? audioSourcePath,
  }) async {
    return outputPath;
  }
}

/// Android 原生硬件 H.264 标注视频编码器（零拷贝读取原生解码帧并叠加 Canvas 标注）。
class AndroidAnnotatedVideoWriter implements AnnotatedVideoWriter {
  static const MethodChannel _channel =
      MethodChannel('com.goodbadminton/native_media');

  bool _started = false;

  @override
  Future<void> start({
    required String outputPath,
    required int width,
    required int height,
    required double fps,
    String? audioSourcePath,
  }) async {
    await _channel.invokeMethod<bool>('startVideoEncoder', {
      'outputPath': outputPath,
      'width': width,
      'height': height,
      'fps': fps,
      'audioSourcePath': audioSourcePath,
    });
    _started = true;
  }

  @override
  Future<void> writeCurrentFrame({
    required double timestampSec,
    required Map<String, dynamic> overlay,
  }) async {
    if (!_started) return;
    await _channel.invokeMethod<bool>('encodeCachedFrame', {
      'timestampSec': timestampSec,
      'overlay': overlay,
    });
  }

  @override
  Future<String?> finish() async {
    if (!_started) return null;
    _started = false;
    return _channel.invokeMethod<String>('finishVideoEncoder');
  }
}

/// Android 原生顺序硬件解码视频流源（基于 MediaExtractor + MediaCodec）：
/// - 采用 `async*` 严格拉取背压：消费者处理完第 k 帧后才解码第 k+1 帧，确保
///   原生缓存帧 `latestDecodedFrame` 100% 与当前推理帧同步、零竞态、恒定单帧内存！
class AndroidVideoFileStreamSource implements FrameStreamSource {
  AndroidVideoFileStreamSource({
    required this.videoPath,
    required this.mediaProcessor,
    this.templateImage,
    this.maxSide = 640,
    this.frameStep = 1,
  });

  final String videoPath;
  final AndroidMediaProcessor mediaProcessor;
  final FrameImage? templateImage;
  final int maxSide;
  final int frameStep;

  int _width = 0;
  int _height = 0;
  double _fps = 30.0;
  int _totalFrames = 0;
  bool _initialized = false;
  bool _paused = false;
  bool _cancelled = false;
  Completer<void>? _resumeCompleter;

  @override
  int? get totalFrames => _totalFrames > 0 ? _totalFrames : null;

  @override
  double get fps => frameStep > 1 ? _fps / frameStep : _fps;

  @override
  int get width => _width;

  @override
  int get height => _height;

  @override
  bool get isRealtime => false;

  @override
  String get sourceLabel => p.basename(videoPath);

  @override
  Stream<FrameData> get frameStream => _pullFrames();

  @override
  Future<void> initialize() async {
    if (_initialized) return;
    final info = await mediaProcessor.openSequentialDecoder(
      videoPath: videoPath,
      maxSide: maxSide,
      frameStep: frameStep,
    );
    _width = (info['width'] as num).toInt();
    _height = (info['height'] as num).toInt();
    _fps = (info['fps'] as num).toDouble();
    _totalFrames = (info['totalFrames'] as num).toInt();

    if (templateImage != null && templateImage!.bytes.isNotEmpty) {
      await mediaProcessor.setTemplateRgb(templateImage!);
    }
    _initialized = true;
  }

  Stream<FrameData> _pullFrames() async* {
    final emptyBytes = Uint8List(0);
    try {
      while (!_cancelled) {
        while (_paused && !_cancelled) {
          _resumeCompleter ??= Completer<void>();
          await _resumeCompleter!.future;
        }
        if (_cancelled) break;

        final map = await mediaProcessor.readNextFrame(includeRgb: false);
        if (map == null) break;

        final frameIdx = (map['frameIndex'] as num).toInt();
        final ts = (map['timestampSec'] as num).toDouble();
        final w = (map['width'] as num).toInt();
        final h = (map['height'] as num).toInt();
        final matchScore = (map['matchScore'] as num?)?.toDouble();

        yield FrameData(
          frameIndex: frameIdx,
          timestampSec: ts,
          image: FrameImage(
            width: w,
            height: h,
            bytes: emptyBytes,
            format: FramePixelFormat.rgb888,
          ),
          isRealtime: false,
          precomputedMatchScore: matchScore,
        );
      }
    } finally {
      await mediaProcessor.closeSequentialDecoder();
    }
  }

  @override
  Future<void> pause() async => _paused = true;

  @override
  Future<void> resume() async {
    _paused = false;
    if (_resumeCompleter != null && !_resumeCompleter!.isCompleted) {
      _resumeCompleter!.complete();
    }
    _resumeCompleter = null;
  }

  @override
  Future<void> cancel() async {
    _cancelled = true;
    await resume();
  }

  @override
  Future<void> dispose() async {
    await cancel();
    await mediaProcessor.closeSequentialDecoder();
  }
}
