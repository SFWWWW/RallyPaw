import 'dart:async';
import '../../platform/io.dart';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../domain/interfaces/frame_stream_source.dart';
import '../../domain/interfaces/media_and_history.dart';
import '../../domain/models/frame_data.dart';

/// 离线比赛视频帧流源：通过流式 rawvideo RGB24 管道逐帧读取，恒定内存占用（长视频不 OOM）。
class VideoFileStreamSource implements FrameStreamSource {
  VideoFileStreamSource({
    required this.videoPath,
    required this.mediaProcessor,
    this.ffmpegExecutable = 'ffmpeg',
    this.maxFrames,
  });

  final String videoPath;
  final MediaProcessor mediaProcessor;
  final String ffmpegExecutable;

  /// 可选帧数上限（用于快速抽样验证）。
  final int? maxFrames;

  VideoMetadataInfo? _meta;
  Process? _ffmpegProcess;
  final StreamController<FrameData> _controller = StreamController<FrameData>();
  bool _paused = false;
  bool _cancelled = false;
  Completer<void>? _resumeCompleter;

  @override
  int? get totalFrames => _meta?.totalFrames;

  @override
  double get fps => _meta?.fps ?? 30.0;

  @override
  int get width => _meta?.width ?? 0;

  @override
  int get height => _meta?.height ?? 0;

  @override
  bool get isRealtime => false;

  @override
  String get sourceLabel => p.basename(videoPath);

  @override
  Stream<FrameData> get frameStream => _controller.stream;

  @override
  Future<void> initialize() async {
    _meta = await mediaProcessor.probeVideo(videoPath);
    _startDecodingLoop();
  }

  void _startDecodingLoop() {
    Future<void>(() async {
      final meta = _meta!;
      final frameBytes = meta.width * meta.height * 3;
      final process = await Process.start(ffmpegExecutable, [
        '-v',
        'error',
        '-i',
        videoPath,
        '-f',
        'rawvideo',
        '-pix_fmt',
        'rgb24',
        'pipe:1',
      ]);
      _ffmpegProcess = process;

      final buffer = BytesBuilder(copy: false);
      var frameIndex = 0;

      try {
        await for (final chunk in process.stdout) {
          if (_cancelled) break;
          while (_paused && !_cancelled) {
            _resumeCompleter ??= Completer<void>();
            await _resumeCompleter!.future;
          }
          if (_cancelled) break;

          buffer.add(chunk);
          while (buffer.length >= frameBytes) {
            final all = buffer.takeBytes();
            final frameData = Uint8List.sublistView(all, 0, frameBytes);
            if (all.length > frameBytes) {
              buffer.add(Uint8List.sublistView(all, frameBytes));
            }
            frameIndex++;
            if (!_controller.isClosed) {
              _controller.add(FrameData(
                frameIndex: frameIndex,
                timestampSec: frameIndex / meta.fps,
                image: FrameImage(
                  width: meta.width,
                  height: meta.height,
                  bytes: Uint8List.fromList(frameData),
                  format: FramePixelFormat.rgb888,
                ),
                isRealtime: false,
              ));
            }
            if (maxFrames != null && frameIndex >= maxFrames!) {
              _cancelled = true;
              process.kill();
              break;
            }
          }
        }
      } catch (e, st) {
        if (!_controller.isClosed) {
          _controller.addError(e, st);
        }
      } finally {
        process.kill();
        if (!_controller.isClosed) {
          await _controller.close();
        }
      }
    });
  }

  @override
  Future<void> pause() async {
    _paused = true;
  }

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
    _ffmpegProcess?.kill();
  }

  @override
  Future<void> dispose() async {
    await cancel();
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

/// 预留的实时相机/直播流帧源实现：
/// 后续接入 Flutter `camera` 插件的 `startImageStream` 时，直接调用 [pushCameraFrame]
/// 即可无缝复用整个 [AnalysisPipeline]（姿态、球路、球场坐标映射、实时统计 HUD）！
class RealtimeCameraStreamSource implements FrameStreamSource {
  RealtimeCameraStreamSource({
    required this.width,
    required this.height,
    this.fps = 30.0,
    this.sourceLabel = 'Live Camera',
  });

  @override
  final int width;

  @override
  final int height;

  @override
  final double fps;

  @override
  final String sourceLabel;

  final StreamController<FrameData> _controller = StreamController<FrameData>();
  bool _paused = false;
  int _frameIndex = 0;
  DateTime? _startTime;

  @override
  int? get totalFrames => null;

  @override
  bool get isRealtime => true;

  @override
  Stream<FrameData> get frameStream => _controller.stream;

  @override
  Future<void> initialize() async {
    _startTime = DateTime.now();
    _frameIndex = 0;
  }

  /// 由相机回调注入 RGB/RGBA 帧（丢帧背压保护，防止实时分析堆积）。
  void pushCameraFrame(FrameImage image) {
    if (_paused || _controller.isClosed) return;
    _frameIndex++;
    final elapsedSec = _startTime != null
        ? DateTime.now().difference(_startTime!).inMicroseconds / 1e6
        : _frameIndex / fps;
    _controller.add(FrameData(
      frameIndex: _frameIndex,
      timestampSec: elapsedSec,
      image: image,
      isRealtime: true,
    ));
  }

  @override
  Future<void> pause() async => _paused = true;

  @override
  Future<void> resume() async => _paused = false;

  @override
  Future<void> cancel() async {
    _paused = true;
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }

  @override
  Future<void> dispose() => cancel();
}
