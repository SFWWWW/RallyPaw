import 'dart:convert';
import '../../platform/io.dart';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/constants/court_constants.dart';
import '../../domain/models/court_models.dart';
import '../../domain/models/detection_record.dart';
import '../../domain/models/point2d.dart';

/// 球场标注缓存与 Python 兼容文件读写（court_annotations.txt + 视频哈希缓存）。
class CourtCacheRepository {
  CourtCacheRepository({required this.cacheDir});

  final Directory cacheDir;

  /// 计算视频文件快速哈希（基于文件名、字节大小与首尾 64KB，毫秒级完成）。
  Future<String> computeVideoHash(String videoPath) async {
    final file = File(videoPath);
    if (!file.existsSync()) {
      return sha256.convert(utf8.encode(videoPath)).toString().substring(0, 16);
    }
    final length = await file.length();
    final raf = await file.open();
    try {
      final headLen = length < 65536 ? length : 65536;
      final head = await raf.read(headLen);
      final bytes = <int>[
        ...utf8.encode('${p.basename(videoPath)}:$length:'),
        ...head,
      ];
      if (length > 65536) {
        await raf.setPosition(length - 65536);
        bytes.addAll(await raf.read(65536));
      }
      return sha256.convert(bytes).toString().substring(0, 16);
    } finally {
      await raf.close();
    }
  }

  Future<void> saveForVideo(String videoPath, CourtAnnotation annotation) async {
    if (!cacheDir.existsSync()) {
      await cacheDir.create(recursive: true);
    }
    final hash = annotation.videoHash ?? await computeVideoHash(videoPath);
    final file = File(p.join(cacheDir.path, 'court_$hash.json'));
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert(annotation.toJson()),
      flush: true,
    );
  }

  Future<CourtAnnotation?> loadForVideo(String videoPath) async {
    final hash = await computeVideoHash(videoPath);
    final file = File(p.join(cacheDir.path, 'court_$hash.json'));
    if (!file.existsSync()) return null;
    try {
      final map = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return CourtAnnotation.fromJson(map);
    } catch (_) {
      return null;
    }
  }

  /// 输出与 Python 版 100% 兼容的 `court_annotations.txt`。
  static Future<File> writeLegacyCourtAnnotationsTxt(
    String outputDir,
    CourtAnnotation annotation,
  ) async {
    final c = annotation.corners.toIntPairs();
    final r = annotation.roi.toCornerPairs();
    final cornersTuple =
        c.map((pt) => '(${pt[0]}, ${pt[1]})').join(', ');
    final roiTuple =
        r.map((pt) => '(${pt[0]}, ${pt[1]})').join(', ');
    final content = 'corners=[$cornersTuple]\n'
        'roi_corners=[$roiTuple]\n'
        'mid_height=${annotation.midHeight}\n';
    final file = File(p.join(outputDir, 'court_annotations.txt'));
    await file.parent.create(recursive: true);
    return file.writeAsString(content, flush: true);
  }
}

/// 标准化结果导出器：严格兼容 Python 版 `metadata.json` 与 `detections.jsonl` (Schema 1.0)，
/// 生成的文件可直接被原项目的 `PlayerPositionVisualizer` 读取生成热力图与散点图。
class DataExporter {
  DataExporter._();

  static Future<File> writeMetadataJson({
    required String path,
    required String videoPath,
    required String videoName,
    required double fps,
    required int totalFrames,
    required double durationSec,
    required int width,
    required int height,
    required String poseModelName,
    required String ballModelName,
    required String? templatePath,
    required CourtCorners corners,
    required Rect2D roi,
    required int midHeight,
    required String outputVideoPath,
    required String detectionsPath,
  }) async {
    final payload = {
      'schema_version': CourtConstants.schemaVersion,
      'video': {
        'path': videoPath,
        'name': videoName,
        'fps': fps,
        'total_frames': totalFrames,
        'duration_sec': durationSec,
        'width': width,
        'height': height,
      },
      'models': {
        'pose': poseModelName,
        'shuttlecock': ballModelName,
      },
      'court': {
        'template_path': templatePath,
        'corners': corners.toIntPairs(),
        'roi_corners': roi.toCornerPairs(),
        'mid_height': midHeight,
        'coordinate_system': {
          'unit': 'meter',
          'width': CourtConstants.courtWidth,
          'length': CourtConstants.courtLength,
        },
      },
      'outputs': {
        'video': outputVideoPath,
        'detections': detectionsPath,
      },
    };

    final file = File(path);
    await file.parent.create(recursive: true);
    return file.writeAsString(
      '${const JsonEncoder.withIndent('  ').convert(payload)}\n',
      flush: true,
    );
  }

  /// 逐行流式写入 `detections.jsonl`（紧凑单行 JSON，与 Python JsonlDetectionWriter 一致）。
  static Future<File> writeDetectionsJsonl(
    String path,
    Iterable<DetectionRecord> records,
  ) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    final sink = file.openWrite(encoding: utf8);
    try {
      for (final rec in records) {
        sink.writeln(jsonEncode(rec.toJson()));
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    return file;
  }

  /// 读取 `detections.jsonl`（支持读取移动端和 Python 版生成的数据文件）。
  static Future<List<DetectionRecord>> readDetectionsJsonl(String path) async {
    final file = File(path);
    if (!file.existsSync()) return const [];
    final lines = await file.readAsLines(encoding: utf8);
    final result = <DetectionRecord>[];
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      result.add(
        DetectionRecord.fromJson(jsonDecode(trimmed) as Map<String, dynamic>),
      );
    }
    return result;
  }
}
