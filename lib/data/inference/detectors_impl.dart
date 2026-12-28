import '../../domain/interfaces/detectors.dart';
import '../../domain/interfaces/onnx_session.dart';
import '../../domain/models/ball_models.dart';
import '../../domain/models/frame_data.dart';
import '../../domain/models/point2d.dart';
import '../../domain/models/pose_models.dart';
import 'android_onnx_session.dart';
import 'tensor_utils.dart';

/// YOLO-Pose 姿态检测器：自动兼容 YOLO26 NMS-Free [1,300,57] 与 YOLO11 [1,56,8400]。
class YoloPoseDetector implements PoseDetector {
  YoloPoseDetector({
    required this.modelPath,
    required this.session,
    this.provider = ExecutionProviderPreference.auto,
    this.boxConfThreshold = 0.25,
    this.inputSize = 640,
  });

  final String modelPath;
  final OnnxSession session;
  final ExecutionProviderPreference provider;
  final double boxConfThreshold;
  final int inputSize;

  @override
  String get name => modelPath.toLowerCase().contains('yolo26')
      ? 'YOLO26-Pose (${session.backendName})'
      : 'YOLO-Pose (${session.backendName})';

  @override
  Future<void> initialize() async {
    if (!session.isLoaded) {
      await session.loadModel(modelPath, provider: provider);
    }
  }

  @override
  Future<PoseDetectionResult> detect(
    FrameImage image, {
    Rect2D? roi,
    double confThreshold = 0.5,
  }) async {
    if (!session.isLoaded) await initialize();

    // 零拷贝原生加速路径（Android 顺序硬件解码器已将当前帧驻留原生内存）
    if (image.bytes.isEmpty && session is AndroidOnnxSession) {
      return (session as AndroidOnnxSession).runYoloPoseOnCachedFrame(
        roi: roi,
        boxConfThreshold: boxConfThreshold,
        keypointConfThreshold: confThreshold,
      );
    }

    final sw = Stopwatch()..start();

    final (crop, offsetX, offsetY) = TensorUtils.cropRoi(image, roi);
    final lb = TensorUtils.preprocessYoloLetterbox(
      crop,
      targetWidth: inputSize,
      targetHeight: inputSize,
      bgrOrder: false,
      normalize01: true,
    );

    final outputs = await session.run({
      'images': TensorData(
        name: 'images',
        shape: [1, 3, inputSize, inputSize],
        floatData: lb.nchwData,
      ),
    });

    final outTensor = outputs['output0'] ?? outputs.values.first;
    final poses = TensorUtils.decodeYoloPoseOutput(
      output: outTensor.floatData,
      shape: outTensor.shape,
      letterbox: lb,
      offsetX: offsetX,
      offsetY: offsetY,
      boxConfThreshold: boxConfThreshold,
      keypointConfThreshold: confThreshold,
    );

    sw.stop();
    return PoseDetectionResult(
      poses: poses,
      inferenceTimeMs: sw.elapsedMicroseconds / 1000.0,
      backendName: name,
    );
  }

  @override
  Future<void> dispose() => session.dispose();
}

/// YOLO11-Ball 羽毛球检测器（images [1,3,640,640] -> output0 [1,5,8400]）。
class YoloBallDetector implements BallDetector {
  YoloBallDetector({
    required this.modelPath,
    required this.session,
    this.provider = ExecutionProviderPreference.auto,
  });

  final String modelPath;
  final OnnxSession session;
  final ExecutionProviderPreference provider;

  @override
  String get name => 'YOLO11-Ball (${session.backendName})';

  @override
  Future<void> initialize() async {
    if (!session.isLoaded) {
      await session.loadModel(modelPath, provider: provider);
    }
  }

  @override
  Future<List<BallCandidate>> detect(
    FrameImage image, {
    Rect2D? roi,
    double confThreshold = 0.18,
  }) async {
    if (!session.isLoaded) await initialize();

    // 零拷贝原生加速路径（支持 v1.01 动态局部 ROI 搜索与原生全图回退）
    if (image.bytes.isEmpty && session is AndroidOnnxSession) {
      return (session as AndroidOnnxSession).runYoloBallOnCachedFrame(
        confThreshold: confThreshold,
        searchRoi: roi,
      );
    }

    // 与 Python 版保持一致：羽毛球检测在整帧执行，后续由 ShuttlecockTracker 按 ROI 过滤
    final lb = TensorUtils.preprocessYoloLetterbox(
      image,
      targetWidth: 640,
      targetHeight: 640,
      bgrOrder: false,
      normalize01: true,
    );

    final outputs = await session.run({
      'images': TensorData(
        name: 'images',
        shape: const [1, 3, 640, 640],
        floatData: lb.nchwData,
      ),
    });

    final outTensor = outputs['output0'] ?? outputs.values.first;
    return TensorUtils.decodeYoloBallOutput(
      output: outTensor.floatData,
      shape: outTensor.shape,
      letterbox: lb,
      fullFrameWidth: image.width,
      fullFrameHeight: image.height,
      confThreshold: confThreshold,
    );
  }

  @override
  Future<void> dispose() => session.dispose();
}

/// RTMPose 两阶段姿态检测器（YOLOX-Nano 人体检测 + RTMPose-S SimCC 姿态估计）。
class RtmPoseDetector implements PoseDetector {
  RtmPoseDetector({
    required this.detModelPath,
    required this.poseModelPath,
    required this.detSession,
    required this.poseSession,
    this.provider = ExecutionProviderPreference.auto,
    this.detScoreThreshold = 0.3,
  });

  final String detModelPath;
  final String poseModelPath;
  final OnnxSession detSession;
  final OnnxSession poseSession;
  final ExecutionProviderPreference provider;
  final double detScoreThreshold;

  @override
  String get name => 'RTMPose (${poseSession.backendName})';

  @override
  Future<void> initialize() async {
    if (!detSession.isLoaded) {
      await detSession.loadModel(detModelPath, provider: provider);
    }
    if (!poseSession.isLoaded) {
      await poseSession.loadModel(poseModelPath, provider: provider);
    }
  }

  @override
  Future<PoseDetectionResult> detect(
    FrameImage image, {
    Rect2D? roi,
    double confThreshold = 0.5,
  }) async {
    if (!detSession.isLoaded || !poseSession.isLoaded) {
      await initialize();
    }
    final sw = Stopwatch()..start();

    final (crop, offsetX, offsetY) = TensorUtils.cropRoi(image, roi);
    final detLb = TensorUtils.preprocessYoloLetterbox(
      crop,
      targetWidth: 416,
      targetHeight: 416,
      bgrOrder: true,
      normalize01: false,
      centerPad: false,
    );

    final detOut = await detSession.run({
      'input': TensorData(
        name: 'input',
        shape: const [1, 3, 416, 416],
        floatData: detLb.nchwData,
      ),
    });

    final dets = detOut['dets'];
    if (dets == null || dets.shape.length < 3) {
      sw.stop();
      return PoseDetectionResult(
        poses: const [],
        inferenceTimeMs: sw.elapsedMicroseconds / 1000.0,
        backendName: name,
      );
    }

    final numBoxes = dets.shape[1];
    final poses = <PlayerPose>[];
    for (var i = 0; i < numBoxes; i++) {
      final base = i * 5;
      final score = dets.floatData[base + 4];
      if (score < detScoreThreshold) continue;

      final x1 = (dets.floatData[base] / detLb.scale).clamp(0.0, crop.width.toDouble());
      final y1 = (dets.floatData[base + 1] / detLb.scale).clamp(0.0, crop.height.toDouble());
      final x2 = (dets.floatData[base + 2] / detLb.scale).clamp(0.0, crop.width.toDouble());
      final y2 = (dets.floatData[base + 3] / detLb.scale).clamp(0.0, crop.height.toDouble());
      if (x2 - x1 < 4 || y2 - y1 < 4) continue;

      final personBox = Rect2D(x1: x1, y1: y1, x2: x2, y2: y2);
      final (personCrop, _, _) = TensorUtils.cropRoi(crop, personBox);
      final poseLb = TensorUtils.preprocessYoloLetterbox(
        personCrop,
        targetWidth: 192,
        targetHeight: 256,
        bgrOrder: true,
        normalize01: false,
        centerPad: false,
      );

      // ImageNet BGR 标准化 (mean=[123.675,116.28,103.53], std=[58.395,57.12,57.375])
      final data = poseLb.nchwData;
      const plane = 192 * 256;
      for (var p = 0; p < plane; p++) {
        data[p] = (data[p] - 103.53) / 57.375;
        data[plane + p] = (data[plane + p] - 116.28) / 57.12;
        data[2 * plane + p] = (data[2 * plane + p] - 123.675) / 58.395;
      }

      final poseOut = await poseSession.run({
        'input': TensorData(
          name: 'input',
          shape: const [1, 3, 256, 192],
          floatData: data,
        ),
      });

      final sx = poseOut['simcc_x'];
      final sy = poseOut['simcc_y'];
      if (sx == null || sy == null) continue;

      final globalBox = Rect2D(
        x1: x1 + offsetX,
        y1: y1 + offsetY,
        x2: x2 + offsetX,
        y2: y2 + offsetY,
      );
      final kps = TensorUtils.decodeSimccKeypoints(
        simccX: sx.floatData,
        simccY: sy.floatData,
        numKeypoints: 17,
        binsX: sx.shape.last,
        binsY: sy.shape.last,
        personCropBox: globalBox,
        confThreshold: confThreshold,
      );
      poses.add(PlayerPose(keypoints: kps, score: score, bbox: globalBox));
    }

    sw.stop();
    return PoseDetectionResult(
      poses: poses,
      inferenceTimeMs: sw.elapsedMicroseconds / 1000.0,
      backendName: name,
    );
  }

  @override
  Future<void> dispose() async {
    await detSession.dispose();
    await poseSession.dispose();
  }
}
