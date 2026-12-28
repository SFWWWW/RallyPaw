import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:good_badminton_app/data/inference/desktop_onnx_session.dart';
import 'package:good_badminton_app/data/inference/detectors_impl.dart';
import 'package:good_badminton_app/data/inference/tensor_utils.dart';
import 'package:good_badminton_app/data/media/ffmpeg_media_processor.dart';
import 'package:good_badminton_app/data/media/frame_stream_sources.dart';
import 'package:good_badminton_app/data/visualization/chart_png_exporter.dart';
import 'package:good_badminton_app/data/visualization/kde_heatmap_engine.dart';
import 'package:good_badminton_app/domain/algorithms/court_auto_detector.dart';
import 'package:good_badminton_app/domain/algorithms/shuttlecock_tracker.dart';
import 'package:good_badminton_app/domain/interfaces/annotated_video_writer.dart';
import 'package:good_badminton_app/domain/interfaces/detectors.dart';
import 'package:good_badminton_app/domain/models/analysis_config.dart';
import 'package:good_badminton_app/domain/models/ball_models.dart';
import 'package:good_badminton_app/domain/models/court_models.dart';
import 'package:good_badminton_app/domain/models/frame_data.dart';
import 'package:good_badminton_app/domain/models/point2d.dart';
import 'package:good_badminton_app/domain/models/pose_models.dart';
import 'package:good_badminton_app/pipeline/analysis_pipeline.dart';
import 'package:good_badminton_app/pipeline/pipeline_state.dart';
import 'package:image/image.dart' as img;

class _FakePoseDetector implements PoseDetector {
  int callCount = 0;

  @override
  String get name => 'FakePose';
  @override
  Future<void> initialize() async {}
  @override
  Future<void> dispose() async {}

  @override
  Future<PoseDetectionResult> detect(
    FrameImage image, {
    Rect2D? roi,
    double confThreshold = 0.5,
  }) async {
    callCount++;
    PlayerPose make(double x, double y) {
      final kps = List<Keypoint>.generate(
        17,
        (_) => const Keypoint(x: 0, y: 0, score: 0),
      );
      kps[15] = Keypoint(x: x - 4, y: y - 10, score: 0.9);
      kps[16] = Keypoint(x: x + 4, y: y - 10, score: 0.9);
      return PlayerPose(keypoints: kps, score: 0.95);
    }

    return PoseDetectionResult(
      poses: [make(320, 180), make(320, 420)],
      inferenceTimeMs: 1.0,
    );
  }
}

class _FakeBallDetector implements BallDetector {
  int callCount = 0;
  final List<Rect2D?> receivedRois = [];

  @override
  String get name => 'FakeBall';
  @override
  Future<void> initialize() async {}
  @override
  Future<void> dispose() async {}

  @override
  Future<List<BallCandidate>> detect(
    FrameImage image, {
    Rect2D? roi,
    double confThreshold = 0.18,
  }) async {
    callCount++;
    receivedRois.add(roi);
    return const [
      BallCandidate(
        point: Point2D(320, 260),
        confidence: 0.85,
        width: 10,
        height: 10,
        areaRatio: 0.0003,
        aspectRatio: 1.0,
      ),
    ];
  }
}

class _SpyVideoWriter implements AnnotatedVideoWriter {
  bool startCalled = false;
  int writtenFrames = 0;

  @override
  Future<void> start({
    required String outputPath,
    required int width,
    required int height,
    required double fps,
    String? audioSourcePath,
  }) async {
    startCalled = true;
  }

  @override
  Future<void> writeCurrentFrame({
    required double timestampSec,
    required Map<String, dynamic> overlay,
  }) async {
    writtenFrames++;
  }

  @override
  Future<String?> finish() async => null;
}

void main() {
  group('TensorUtils Pre/Post-Processing', () {
    test('decodes YOLO11-Ball [1,5,N] and YOLO11-Pose [1,56,N] tensors accurately', () {
      final frame = FrameImage(
        width: 1280,
        height: 720,
        bytes: Uint8List(1280 * 720 * 3),
      );
      final lb = TensorUtils.preprocessYoloLetterbox(frame);
      expect(lb.scale, closeTo(0.5, 1e-6));
      expect(lb.padY, 140.0);

      // 合成一个 [1, 5, 2] 羽毛球输出，锚点 0 处于输入 (320, 320) -> 原图 (640, 360)
      final ballOut = Float32List(5 * 2);
      ballOut[0 * 2 + 0] = 320;
      ballOut[1 * 2 + 0] = 320;
      ballOut[2 * 2 + 0] = 10;
      ballOut[3 * 2 + 0] = 10;
      ballOut[4 * 2 + 0] = 0.92;
      final balls = TensorUtils.decodeYoloBallOutput(
        output: ballOut,
        shape: const [1, 5, 2],
        letterbox: lb,
        fullFrameWidth: 1280,
        fullFrameHeight: 720,
      );
      expect(balls.length, 1);
      expect(balls.first.point.x, closeTo(640, 2));
      expect(balls.first.point.y, closeTo(360, 2));

      // 合成一个 [1, 56, 1] 姿态输出
      final poseOut = Float32List(56);
      poseOut[0] = 320;
      poseOut[1] = 320;
      poseOut[2] = 60;
      poseOut[3] = 120;
      poseOut[4] = 0.90;
      // 左踝 15 & 右踝 16
      poseOut[5 + 15 * 3] = 310;
      poseOut[5 + 15 * 3 + 1] = 360;
      poseOut[5 + 15 * 3 + 2] = 0.95;
      poseOut[5 + 16 * 3] = 330;
      poseOut[5 + 16 * 3 + 1] = 360;
      poseOut[5 + 16 * 3 + 2] = 0.95;

      final poses = TensorUtils.decodeYoloPoseOutput(
        output: poseOut,
        shape: const [1, 56, 1],
        letterbox: lb,
      );
      expect(poses.length, 1);
      expect(poses.first.footCentroid, isNotNull);
      expect(poses.first.footCentroid!.x, closeTo(640, 2));
    });

    test('decodes YOLO26-Pose NMS-free [1,300,57] tensor accurately', () {
      final frame = FrameImage(
        width: 1280,
        height: 720,
        bytes: Uint8List(1280 * 720 * 3),
      );
      final lb = TensorUtils.preprocessYoloLetterbox(frame);

      final out = Float32List(300 * 57);
      // Row 0: low-confidence detection (should be ignored)
      out[0 * 57 + 4] = 0.10;
      out[0 * 57 + 5] = 0.0;

      // Row 1: non-person classId=1 with high score (should be ignored)
      out[1 * 57 + 4] = 0.95;
      out[1 * 57 + 5] = 1.0;

      // Row 2: valid person classId=0 in letterbox [280,200,360,440]
      final b2 = 2 * 57;
      out[b2 + 0] = 280;
      out[b2 + 1] = 200;
      out[b2 + 2] = 360;
      out[b2 + 3] = 440;
      out[b2 + 4] = 0.91;
      out[b2 + 5] = 0.0;
      // Wrists 9, 10 and ankles 15, 16
      out[b2 + 6 + 9 * 3] = 295;
      out[b2 + 6 + 9 * 3 + 1] = 290;
      out[b2 + 6 + 9 * 3 + 2] = 0.88;
      out[b2 + 6 + 10 * 3] = 345;
      out[b2 + 6 + 10 * 3 + 1] = 280;
      out[b2 + 6 + 10 * 3 + 2] = 0.92;
      out[b2 + 6 + 15 * 3] = 310;
      out[b2 + 6 + 15 * 3 + 1] = 360;
      out[b2 + 6 + 15 * 3 + 2] = 0.96;
      out[b2 + 6 + 16 * 3] = 330;
      out[b2 + 6 + 16 * 3 + 1] = 360;
      out[b2 + 6 + 16 * 3 + 2] = 0.94;

      final poses = TensorUtils.decodeYoloPoseOutput(
        output: out,
        shape: const [1, 300, 57],
        letterbox: lb,
      );
      expect(poses.length, 1);
      expect(poses.first.score, closeTo(0.91, 1e-4));
      expect(poses.first.bbox, isNotNull);
      expect(poses.first.bbox!.x1, closeTo(560, 2));
      expect(poses.first.bbox!.x2, closeTo(720, 2));
      expect(poses.first.footCentroid, isNotNull);
      expect(poses.first.footCentroid!.x, closeTo(640, 2));
      expect(poses.first.keypoints[10].x, closeTo(690, 2));
    });

    test('decodes RTMPose SimCC output accurately', () {
      const kps = 17;
      const bx = 384;
      const by = 512;
      final simX = Float32List(kps * bx);
      final simY = Float32List(kps * by);
      // 设置关键点 0 峰值在 (192, 256) -> 归一化中点
      simX[0 * bx + 192] = 0.95;
      simY[0 * by + 256] = 0.92;

      final decoded = TensorUtils.decodeSimccKeypoints(
        simccX: simX,
        simccY: simY,
        numKeypoints: kps,
        binsX: bx,
        binsY: by,
        personCropBox: const Rect2D(x1: 100, y1: 200, x2: 292, y2: 456),
      );
      expect(decoded[0].x, closeTo(196, 1.0));
      expect(decoded[0].y, closeTo(328, 1.0));
      expect(decoded[1].isValid, isFalse);
    });
  });

  group('KDE Heatmap, PNG Export & Unified Pipeline (Realtime Stream Source)', () {
    test('generates KDE grid and exports valid heatmap/scatter PNGs', () async {
      final tmp = await Directory.systemTemp.createTemp('gb_chart_test_');
      try {
        final upper = [
          const Point2D(2.5, 3.0),
          const Point2D(3.0, 3.5),
          const Point2D(3.2, 2.8),
        ];
        final lower = [
          const Point2D(3.1, 10.2),
          const Point2D(2.8, 10.8),
          const Point2D(3.4, 9.9),
        ];
        final grid = KdeHeatmapEngine.computeGrid(upper);
        expect(grid.maxDensity, greaterThan(0));

        final hm = await ChartPngExporter.exportHeatmapPng(
          outputPath: '${tmp.path}/hm.png',
          upperCourtPoints: upper,
          lowerCourtPoints: lower,
          width: 300,
          height: 550,
        );
        final sc = await ChartPngExporter.exportScatterPng(
          outputPath: '${tmp.path}/sc.png',
          upperCourtPoints: upper,
          lowerCourtPoints: lower,
          width: 300,
          height: 550,
        );
        expect(hm.existsSync(), isTrue);
        expect(hm.lengthSync(), greaterThan(1000));
        expect(sc.existsSync(), isTrue);
        expect(sc.lengthSync(), greaterThan(1000));
      } finally {
        await tmp.delete(recursive: true);
      }
    });

    test('AnalysisPipeline consumes RealtimeCameraStreamSource and exports all files', () async {
      final tmp = await Directory.systemTemp.createTemp('gb_pipe_test_');
      try {
        final source = RealtimeCameraStreamSource(width: 640, height: 480, fps: 30);
        const court = CourtAnnotation(
          corners: CourtCorners(
            topLeft: Point2D(120, 60),
            topRight: Point2D(520, 60),
            bottomRight: Point2D(580, 440),
            bottomLeft: Point2D(60, 440),
          ),
          roi: Rect2D(x1: 40, y1: 0, x2: 600, y2: 479),
          midHeight: 250,
          imageWidth: 640,
          imageHeight: 480,
        );

        final pipeline = AnalysisPipeline(
          frameSource: source,
          poseDetector: _FakePoseDetector(),
          ballDetector: _FakeBallDetector(),
          courtAnnotation: court,
          config: const AnalysisConfig(generatePositionCharts: true),
          outputDir: tmp.path,
        );

        final runFuture = pipeline.run();

        // 模拟推入 8 帧实时图像，然后结束流
        await Future<void>.delayed(const Duration(milliseconds: 30));
        final blank = FrameImage(width: 640, height: 480, bytes: Uint8List(640 * 480 * 3));
        for (var i = 0; i < 8; i++) {
          source.pushCameraFrame(blank);
        }
        await source.cancel();

        final result = await runFuture;
        expect(result, isNotNull);
        expect(pipeline.currentState.status, PipelineStatus.completed);
        expect(result!.records.length, 8);
        expect(File(result.detectionsPath).existsSync(), isTrue);
        expect(File(result.metadataPath).existsSync(), isTrue);
        expect(File('${tmp.path}/court_annotations.txt').existsSync(), isTrue);
        expect(result.heatmapPath, isNotNull);
        expect(File(result.heatmapPath!).existsSync(), isTrue);
      } finally {
        await tmp.delete(recursive: true);
      }
    });
  });

  group('v1.01 Turbo Mode (Frame-Skipping, Dynamic Ball ROI & Skip-Encoding)', () {
    test('AnalysisConfig.withTurboMode applies and resets turbo presets cleanly', () {
      const base = AnalysisConfig();
      expect(base.turboMode, isFalse);
      expect(base.frameStride, 1);
      expect(base.poseInferenceInterval, 1);

      final turbo = base.withTurboMode(true);
      expect(turbo.turboMode, isTrue);
      expect(turbo.poseMode, ModelTier.lightweight);
      expect(turbo.frameStride, 2);
      expect(turbo.poseInferenceInterval, 3);
      expect(turbo.useParallelInference, isTrue);
      expect(turbo.useDynamicBallRoi, isTrue);
      expect(turbo.skipVideoEncoding, isFalse);

      final restored = turbo.withTurboMode(false);
      expect(restored.turboMode, isFalse);
      expect(restored.frameStride, 1);
      expect(restored.poseInferenceInterval, 1);
      expect(restored.useDynamicBallRoi, isFalse);
    });

    test('ShuttlecockTracker.predictSearchRoi predicts clamped ROI and falls back after misses', () {
      final tracker = ShuttlecockTracker();
      expect(tracker.predictSearchRoi(640, 480), isNull);

      tracker.updateTrajectory(const Point2D(100, 100));
      tracker.updateTrajectory(const Point2D(120, 110));
      // 线性外推下一点为 (140, 120)，默认 320x320 窗口应裁剪至 [0, 300] x [0, 280]
      final roi = tracker.predictSearchRoi(640, 480, windowSize: 320);
      expect(roi, isNotNull);
      expect(roi!.x1, closeTo(0.0, 1e-6));
      expect(roi.y1, closeTo(0.0, 1e-6));
      expect(roi.x2, closeTo(300.0, 1e-6));
      expect(roi.y2, closeTo(280.0, 1e-6));

      // 连续丢失 3 帧后应自动回退整帧（返回 null）
      tracker.updateTrajectory(null);
      tracker.updateTrajectory(null);
      expect(tracker.predictSearchRoi(640, 480), isNotNull);
      tracker.updateTrajectory(null);
      expect(tracker.predictSearchRoi(640, 480), isNull);
    });

    test('AnalysisPipeline skips pose inference by interval, uses dynamic ball ROI, and skips MP4 encoding', () async {
      final tmp = await Directory.systemTemp.createTemp('gb_turbo_test_');
      try {
        final source = RealtimeCameraStreamSource(width: 640, height: 480, fps: 30);
        const court = CourtAnnotation(
          corners: CourtCorners(
            topLeft: Point2D(120, 60),
            topRight: Point2D(520, 60),
            bottomRight: Point2D(580, 440),
            bottomLeft: Point2D(60, 440),
          ),
          roi: Rect2D(x1: 40, y1: 0, x2: 600, y2: 479),
          midHeight: 250,
          imageWidth: 640,
          imageHeight: 480,
        );

        final poseDet = _FakePoseDetector();
        final ballDet = _FakeBallDetector();
        final spyWriter = _SpyVideoWriter();

        final turboConfig = const AnalysisConfig().withTurboMode(true).copyWith(
              poseInferenceInterval: 3,
              useDynamicBallRoi: true,
              skipVideoEncoding: true,
              generatePositionCharts: false,
            );

        final pipeline = AnalysisPipeline(
          frameSource: source,
          poseDetector: poseDet,
          ballDetector: ballDet,
          courtAnnotation: court,
          config: turboConfig,
          outputDir: tmp.path,
          videoWriter: spyWriter,
        );

        final runFuture = pipeline.run();
        await Future<void>.delayed(const Duration(milliseconds: 30));
        final blank = FrameImage(width: 640, height: 480, bytes: Uint8List(640 * 480 * 3));
        for (var i = 0; i < 9; i++) {
          source.pushCameraFrame(blank);
        }
        await source.cancel();

        final result = await runFuture;
        expect(result, isNotNull);
        expect(result!.turboMode, isTrue);
        expect(result.records.length, 9);
        // 第 1, 4, 7 帧运行姿态推理，其余 6 帧跳过并复用姿态
        expect(poseDet.callCount, 3);
        expect(result.poseSkippedFrames, 6);
        expect(pipeline.currentState.poseSkippedFrames, 6);
        // 羽毛球保持逐帧检测（9 次），且第 1 帧全图（null）、后续帧启用局部预测 ROI
        expect(ballDet.callCount, 9);
        expect(ballDet.receivedRois.first, isNull);
        expect(ballDet.receivedRois[1], isNotNull);
        // 跳过 MP4 编码生效
        expect(spyWriter.startCalled, isFalse);
        expect(spyWriter.writtenFrames, 0);
        expect(result.annotatedVideoPath, isNull);
      } finally {
        await tmp.delete(recursive: true);
      }
    });
  });

  group('Real ONNX Model & Court Auto-Detection Integration', () {
    test(
      'runs real yolo26n-pose.onnx, yolo11s-ball.onnx & CourtAutoDetector on demo.png',
      timeout: const Timeout(Duration(seconds: 90)),
      () async {
      final demoImgFile = File(r'D:\AI\Good-Badminton-main\templates\demo.png');
      final poseModel = File('assets/models/yolo26n-pose.onnx');
      final ballModel = File('assets/models/yolo11s-ball.onnx');
      if (!demoImgFile.existsSync() || !poseModel.existsSync() || !ballModel.existsSync()) {
        markTestSkipped('Local demo.png or ONNX weights not found in workspace');
        return;
      }

      final sw = Stopwatch()..start();
      final decoded = img.decodeImage(await demoImgFile.readAsBytes())!;
      final frame = FfmpegMediaProcessor.imageToFrameImage(decoded);
      // ignore: avoid_print
      print('[Bench] Decode demo.png (${frame.width}x${frame.height}): ${sw.elapsedMilliseconds}ms');

      // 1. 球场自动检测验证
      sw.reset();
      final courtDetector = CourtAutoDetector();
      final courtRes = courtDetector.detectCourtSync(frame);
      // ignore: avoid_print
      print('[Bench] CourtAutoDetector: ${sw.elapsedMilliseconds}ms, success=${courtRes.isSuccess}, score=${courtRes.score}, corners=${courtRes.corners?.toIntPairs()}, details=${courtRes.details}');
      expect(courtRes.isSuccess, isTrue, reason: 'CourtAutoDetector should detect demo.png court');
      expect(courtRes.corners, isNotNull);
      expect(courtRes.roi, isNotNull);

      // 2. 真实 ONNX 姿态推理验证
      sw.reset();
      final poseSession = DesktopOnnxSession();
      final poseDetector = YoloPoseDetector(
        modelPath: poseModel.absolute.path,
        session: poseSession,
      );
      final poseRes = await poseDetector.detect(frame, roi: courtRes.roi);
      // ignore: avoid_print
      print('[Bench] YoloPoseDetector (${poseDetector.name}): ${sw.elapsedMilliseconds}ms, poses=${poseRes.poses.length}');
      expect(poseRes.poses.length, greaterThanOrEqualTo(2),
          reason: 'YOLO26-Pose should detect both players in demo.png');
      await poseDetector.dispose();

      // 3. 真实 ONNX 羽毛球推理验证（至少完整前向无报错）
      sw.reset();
      final ballSession = DesktopOnnxSession();
      final ballDetector = YoloBallDetector(
        modelPath: ballModel.absolute.path,
        session: ballSession,
      );
      final balls = await ballDetector.detect(frame, roi: courtRes.roi);
      // ignore: avoid_print
      print('[Bench] YoloBallDetector (real ONNX): ${sw.elapsedMilliseconds}ms, balls=${balls.length}');
      expect(balls, isA<List<BallCandidate>>());
      await ballDetector.dispose();
    },
    );
  });
}
