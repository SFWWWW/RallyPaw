import 'package:flutter/services.dart';

import '../../domain/interfaces/onnx_session.dart';
import '../../domain/models/ball_models.dart';
import '../../domain/models/point2d.dart';
import '../../domain/models/pose_models.dart';

/// Android 真机 ONNX Runtime Mobile 会话实现：
/// - 通用张量接口 [run]（兼容 RTMPose 等多模型）
/// - 零拷贝极速原生 YOLO 接口 [runYoloPoseOnCachedFrame] / [runYoloBallOnCachedFrame]
///   直接在 Kotlin 层完成 Letterbox + ORT 推理 + NMS 过滤，每帧仅回传 <2KB 检测结果。
class AndroidOnnxSession implements OnnxSession {
  static const MethodChannel _channel =
      MethodChannel('com.goodbadminton/native_onnx');

  int? _sessionId;
  String _providerName = 'CPU (ARM NEON)';

  @override
  String get backendName => 'ONNX Runtime Android ($_providerName)';

  @override
  bool get isLoaded => _sessionId != null;

  @override
  Future<void> loadModel(
    String modelPath, {
    ExecutionProviderPreference provider = ExecutionProviderPreference.auto,
  }) async {
    await dispose();
    final res = await _channel.invokeMapMethod<String, dynamic>(
      'loadModel',
      {
        'modelPath': modelPath,
        'provider': provider.name,
      },
    );
    if (res == null || res['sessionId'] == null) {
      throw StateError('Android ONNX loadModel failed for $modelPath');
    }
    _sessionId = (res['sessionId'] as num).toInt();
    _providerName = (res['provider'] as String?) ?? 'CPU (ARM NEON)';
  }

  /// 零拷贝原生 YOLO11-Pose 推理（直接读取原生解码器缓存帧）。
  Future<PoseDetectionResult> runYoloPoseOnCachedFrame({
    Rect2D? roi,
    double boxConfThreshold = 0.25,
    double keypointConfThreshold = 0.5,
  }) async {
    final sid = _sessionId;
    if (sid == null) {
      throw StateError('AndroidOnnxSession is not loaded');
    }

    final res = await _channel.invokeMapMethod<String, dynamic>(
      'runYoloPoseOnCachedFrame',
      {
        'sessionId': sid,
        'roiX1': roi != null ? roi.x1.floor() : 0,
        'roiY1': roi != null ? roi.y1.floor() : 0,
        'roiX2': roi != null ? roi.x2.ceil() : -1,
        'roiY2': roi != null ? roi.y2.ceil() : -1,
        'boxConf': boxConfThreshold,
        'kpConf': keypointConfThreshold,
      },
    );
    if (res == null) return PoseDetectionResult.empty;

    final ms = (res['ms'] as num?)?.toDouble() ?? 0.0;
    final rawPoses = (res['poses'] as List<dynamic>?) ?? const [];
    final poses = <PlayerPose>[];

    for (final item in rawPoses) {
      final map = Map<String, dynamic>.from(item as Map);
      final score = (map['score'] as num).toDouble();
      final bboxList = (map['bbox'] as List<dynamic>)
          .map((e) => (e as num).toDouble())
          .toList(growable: false);
      final kpsFlat = (map['kps'] as List<dynamic>)
          .map((e) => (e as num).toDouble())
          .toList(growable: false);

      final kps = List<Keypoint>.generate(
        17,
        (k) => Keypoint(
          x: kpsFlat[k * 3],
          y: kpsFlat[k * 3 + 1],
          score: kpsFlat[k * 3 + 2],
        ),
        growable: false,
      );

      poses.add(PlayerPose(
        keypoints: kps,
        score: score,
        bbox: Rect2D(
          x1: bboxList[0],
          y1: bboxList[1],
          x2: bboxList[2],
          y2: bboxList[3],
        ),
      ));
    }

    return PoseDetectionResult(
      poses: poses,
      inferenceTimeMs: ms,
      backendName: backendName,
    );
  }

  /// 零拷贝原生 YOLO11-Ball 推理（直接读取原生解码器缓存帧）。
  Future<List<BallCandidate>> runYoloBallOnCachedFrame({
    double confThreshold = 0.18,
  }) async {
    final sid = _sessionId;
    if (sid == null) {
      throw StateError('AndroidOnnxSession is not loaded');
    }

    final rawList = await _channel.invokeListMethod<dynamic>(
      'runYoloBallOnCachedFrame',
      {
        'sessionId': sid,
        'conf': confThreshold,
      },
    );
    if (rawList == null) return const [];

    return rawList.map((item) {
      final map = Map<String, dynamic>.from(item as Map);
      return BallCandidate(
        point: Point2D(
          (map['x'] as num).toDouble(),
          (map['y'] as num).toDouble(),
        ),
        confidence: (map['conf'] as num).toDouble(),
        width: (map['w'] as num).toDouble(),
        height: (map['h'] as num).toDouble(),
        areaRatio: (map['areaRatio'] as num).toDouble(),
        aspectRatio: (map['aspectRatio'] as num).toDouble(),
      );
    }).toList(growable: false);
  }

  @override
  Future<Map<String, TensorData>> run(Map<String, TensorData> inputs) async {
    final sid = _sessionId;
    if (sid == null) {
      throw StateError('AndroidOnnxSession is not loaded');
    }

    final names = <String>[];
    final shapes = <List<int>>[];
    final buffers = <Uint8List>[];

    for (final entry in inputs.entries) {
      names.add(entry.key);
      shapes.add(entry.value.shape);
      final f32 = entry.value.floatData;
      buffers.add(
        Uint8List.fromList(
          f32.buffer.asUint8List(f32.offsetInBytes, f32.lengthInBytes),
        ),
      );
    }

    final raw = await _channel.invokeMapMethod<String, dynamic>(
      'runInference',
      {
        'sessionId': sid,
        'inputNames': names,
        'inputShapes': shapes,
        'inputBuffers': buffers,
      },
    );
    if (raw == null) {
      throw StateError('Android ONNX runInference returned null');
    }

    final out = <String, TensorData>{};
    for (final entry in raw.entries) {
      final item = Map<String, dynamic>.from(entry.value as Map);
      final shape = (item['shape'] as List<dynamic>)
          .map((e) => (e as num).toInt())
          .toList(growable: false);
      final bytes = item['bytes'] as Uint8List;
      final aligned = Uint8List.fromList(bytes);
      final floats = aligned.buffer.asFloat32List(0, aligned.lengthInBytes ~/ 4);
      out[entry.key] = TensorData(
        name: entry.key,
        shape: shape,
        floatData: floats,
      );
    }
    return out;
  }

  @override
  Future<void> dispose() async {
    final sid = _sessionId;
    _sessionId = null;
    if (sid != null) {
      try {
        await _channel.invokeMethod<bool>('releaseModel', {'sessionId': sid});
      } catch (_) {}
    }
  }
}
