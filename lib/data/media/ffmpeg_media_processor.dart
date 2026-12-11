import 'dart:convert';
import '../../platform/io.dart';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../../domain/interfaces/media_and_history.dart';
import '../../domain/models/frame_data.dart';

/// 跨平台媒体处理器：
/// - 桌面环境直接调用系统 `ffmpeg` / `ffprobe`
/// - 移动端可通过注入原生回调（MethodChannel -> MediaCodec/AVFoundation/FFmpegKit）无缝接入
class FfmpegMediaProcessor implements MediaProcessor {
  FfmpegMediaProcessor({
    this.ffmpegExecutable = 'ffmpeg',
    this.ffprobeExecutable = 'ffprobe',
  });

  final String ffmpegExecutable;
  final String ffprobeExecutable;

  @override
  Future<VideoMetadataInfo> probeVideo(String videoPath) async {
    final result = await Process.run(ffprobeExecutable, [
      '-v',
      'quiet',
      '-print_format',
      'json',
      '-show_streams',
      '-show_format',
      videoPath,
    ]);
    if (result.exitCode != 0) {
      throw StateError('ffprobe failed for $videoPath: ${result.stderr}');
    }

    final json = jsonDecode(result.stdout as String) as Map<String, dynamic>;
    final streams = (json['streams'] as List<dynamic>? ?? const [])
        .cast<Map<String, dynamic>>();

    Map<String, dynamic>? videoStream;
    var hasAudio = false;
    for (final s in streams) {
      if (s['codec_type'] == 'video' && videoStream == null) {
        videoStream = s;
      } else if (s['codec_type'] == 'audio') {
        hasAudio = true;
      }
    }
    if (videoStream == null) {
      throw StateError('No video stream found in $videoPath');
    }

    final width = (videoStream['width'] as num).toInt();
    final height = (videoStream['height'] as num).toInt();
    final fps = _parseFraction(
      (videoStream['avg_frame_rate'] ?? videoStream['r_frame_rate']) as String?,
    );
    final format = (json['format'] as Map<String, dynamic>?) ?? const {};
    final duration = double.tryParse(
          (videoStream['duration'] ?? format['duration'])?.toString() ?? '',
        ) ??
        0.0;
    final nbFrames = int.tryParse(videoStream['nb_frames']?.toString() ?? '') ??
        (duration * fps).round();

    return VideoMetadataInfo(
      path: videoPath,
      width: width,
      height: height,
      fps: fps > 0 ? fps : 30.0,
      totalFrames: nbFrames,
      durationSec: duration > 0 ? duration : (fps > 0 ? nbFrames / fps : 0.0),
      hasAudio: hasAudio,
    );
  }

  @override
  Future<FrameImage> extractFrameAt(String videoPath, double timeSec) async {
    final res = await Process.run(
      ffmpegExecutable,
      [
        '-ss',
        timeSec.toStringAsFixed(3),
        '-i',
        videoPath,
        '-frames:v',
        '1',
        '-f',
        'image2pipe',
        '-vcodec',
        'png',
        'pipe:1',
      ],
      stdoutEncoding: null,
    );
    if (res.exitCode != 0) {
      throw StateError('ffmpeg extractFrameAt failed: ${res.stderr}');
    }
    final pngBytes = res.stdout as List<int>;
    final decoded = img.decodePng(Uint8List.fromList(pngBytes));
    if (decoded == null) {
      throw StateError('Unable to decode extracted PNG frame');
    }
    return imageToFrameImage(decoded);
  }

  @override
  Future<String> encodeAnnotatedVideo({
    required String framesPattern,
    required double fps,
    required String outputPath,
    String? audioSourcePath,
  }) async {
    final outDir = Directory(p.dirname(outputPath));
    if (!outDir.existsSync()) {
      await outDir.create(recursive: true);
    }

    final args = <String>[
      '-y',
      '-framerate',
      fps.toStringAsFixed(3),
      '-i',
      framesPattern,
    ];
    if (audioSourcePath != null && File(audioSourcePath).existsSync()) {
      args.addAll(['-i', audioSourcePath, '-map', '0:v:0', '-map', '1:a:0?', '-shortest']);
    } else {
      args.addAll(['-map', '0:v:0', '-an']);
    }
    args.addAll([
      '-c:v',
      'libx264',
      '-preset',
      'medium',
      '-crf',
      '20',
      '-pix_fmt',
      'yuv420p',
      '-c:a',
      'aac',
      '-b:a',
      '160k',
      '-movflags',
      '+faststart',
      outputPath,
    ]);

    final res = await Process.run(ffmpegExecutable, args);
    if (res.exitCode != 0) {
      throw StateError('ffmpeg encode failed: ${res.stderr}');
    }
    return outputPath;
  }

  static FrameImage imageToFrameImage(img.Image decoded) {
    final w = decoded.width;
    final h = decoded.height;
    final out = Uint8List(w * h * 3);
    var offset = 0;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final px = decoded.getPixel(x, y);
        out[offset++] = px.r.toInt();
        out[offset++] = px.g.toInt();
        out[offset++] = px.b.toInt();
      }
    }
    return FrameImage(
      width: w,
      height: h,
      bytes: out,
      format: FramePixelFormat.rgb888,
    );
  }

  static double _parseFraction(String? raw) {
    if (raw == null || raw.isEmpty) return 30.0;
    final parts = raw.split('/');
    if (parts.length == 2) {
      final numVal = double.tryParse(parts[0]) ?? 30.0;
      final denVal = double.tryParse(parts[1]) ?? 1.0;
      return denVal > 0 ? numVal / denVal : 30.0;
    }
    return double.tryParse(raw) ?? 30.0;
  }
}
