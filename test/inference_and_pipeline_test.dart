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

  group('Real ONNX Model & Court Auto-Detection Integration', () {
    test(
      'runs real yolo11n-pose.onnx, yolo11s-ball.onnx & CourtAutoDetector on demo.png',
      timeout: const Timeout(Duration(seconds: 90)),
      () async {
      final demoImgFile = File(r'D:\AI\Good-Badminton-main\templates\demo.png');
      final poseModel = File('assets/models/yolo11n-pose.onnx');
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
      print('[Bench] YoloPoseDetector (real ONNX): ${sw.elapsedMilliseconds}ms, poses=${poseRes.poses.length}');
      expect(poseRes.poses, isNotEmpty, reason: 'YOLO11-Pose should detect players in demo.png');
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
