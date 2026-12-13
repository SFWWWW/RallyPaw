import 'dart:async';
import 'dart:convert';
import '../platform/io.dart';

import 'package:path/path.dart' as p;

import '../core/i18n/app_strings.dart';
import '../data/inference/android_onnx_session.dart';
import '../data/inference/detectors_impl.dart';
import '../data/repositories/court_cache_and_export.dart';
import '../data/visualization/chart_png_exporter.dart';
import '../domain/algorithms/court_mapper.dart';
import '../domain/algorithms/player_tracker.dart';
import '../domain/algorithms/rally_detector.dart';
import '../domain/algorithms/shot_analytics_engine.dart';
import '../domain/algorithms/shuttlecock_tracker.dart';
import '../domain/interfaces/annotated_video_writer.dart';
import '../domain/interfaces/detectors.dart';
import '../domain/interfaces/frame_stream_source.dart';
import '../domain/models/analysis_config.dart';
import '../domain/models/ball_models.dart';
import '../domain/models/court_models.dart';
import '../domain/models/detection_record.dart';
import '../domain/models/frame_data.dart';
import '../domain/models/point2d.dart';
import '../domain/models/pose_models.dart';
import 'pipeline_state.dart';

/// 统一羽毛球分析流水线总控器：
/// - 消费统一的 [FrameStreamSource]（天然同时支持离线视频与未来实时相机流）
/// - 串联：回合视图匹配 -> 姿态推理(ROI) -> 羽毛球推理(整帧) -> 轨迹门控 -> 球员统计 -> JSONL/Metadata/图表导出
/// - 支持暂停 / 恢复 / 取消与实时进度 ETA 推送
class AnalysisPipeline {
  AnalysisPipeline({
    required this.frameSource,
    required this.poseDetector,
    required this.ballDetector,
    required this.courtAnnotation,
    required this.config,
    required this.outputDir,
    this.templateImage,
    this.templatePath,
    this.videoWriter,
    this.audioSourcePath,
  });

  final FrameStreamSource frameSource;
  final PoseDetector poseDetector;
  final BallDetector ballDetector;
  final CourtAnnotation courtAnnotation;
  final AnalysisConfig config;
  final String outputDir;
  final FrameImage? templateImage;
  final String? templatePath;
  final AnnotatedVideoWriter? videoWriter;
  final String? audioSourcePath;

  final StreamController<PipelineState> _stateController =
      StreamController<PipelineState>.broadcast();

  PipelineState _state = const PipelineState();
  bool _paused = false;
  bool _cancelled = false;
  Completer<void>? _resumeCompleter;

  Stream<PipelineState> get stateStream => _stateController.stream;
  PipelineState get currentState => _state;

  void _emit(PipelineState next) {
    _state = next;
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
  }

  Future<void> pause() async {
    _paused = true;
    await frameSource.pause();
    _emit(_state.copyWith(status: PipelineStatus.paused));
  }

  Future<void> resume() async {
    _paused = false;
    await frameSource.resume();
    if (_resumeCompleter != null && !_resumeCompleter!.isCompleted) {
      _resumeCompleter!.complete();
    }
    _resumeCompleter = null;
    _emit(_state.copyWith(status: PipelineStatus.running));
  }

  Future<void> cancel() async {
    _cancelled = true;
    await resume();
    await frameSource.cancel();
    _emit(_state.copyWith(status: PipelineStatus.cancelled));
  }

  /// 执行完整分析流程并返回结构化结果摘要。
  Future<PipelineRunResult?> run() async {
    final sw = Stopwatch()..start();
    _cancelled = false;
    _paused = false;

    try {
      _emit(_state.copyWith(status: PipelineStatus.initializing));
      await Directory(outputDir).create(recursive: true);

      await Future.wait([
        frameSource.initialize(),
        poseDetector.initialize(),
        ballDetector.initialize(),
      ]);

      final fps = frameSource.fps > 0 ? frameSource.fps : 30.0;
      final totalFrames = frameSource.totalFrames;
      final videoName = p.basenameWithoutExtension(frameSource.sourceLabel);
      final outVideoPath = p.join(outputDir, 'detect_$videoName.mp4');

      final courtMapper = CourtMapper(courtAnnotation.corners);
      final playerTracker = PlayerTracker(
        courtMapper: courtMapper,
        thresholdY: courtAnnotation.midHeight,
        fps: fps,
      );
      final shuttleTracker = ShuttlecockTracker();
      final rallyDetector = RallyDetector();
      if (templateImage != null) {
        rallyDetector.setTemplate(templateImage!);
      }

      // 启动硬件 H.264 标注视频编码器（若平台提供 videoWriter 且未开启纯数据跳过编码）
      var encoderActive = false;
      if (!config.skipVideoEncoding &&
          videoWriter != null &&
          frameSource.width > 0 &&
          frameSource.height > 0) {
        try {
          await videoWriter!.start(
            outputPath: outVideoPath,
            width: frameSource.width,
            height: frameSource.height,
            fps: fps,
            audioSourcePath: config.keepAudio ? audioSourcePath : null,
          );
          encoderActive = true;
        } catch (_) {
          encoderActive = false;
        }
      }

      // 预序列化静态球场线与 ROI，避免每帧重复构造
      final flatCourtLines = <double>[];
      if (config.showCourtLines) {
        for (final line in courtMapper.overlayLines) {
          flatCourtLines.addAll([
            line.start.x,
            line.start.y,
            line.end.x,
            line.end.y,
            line.weight,
          ]);
        }
      }
      final roiList = config.showPoseRoi
          ? <double>[
              courtAnnotation.roi.x1,
              courtAnnotation.roi.y1,
              courtAnnotation.roi.x2,
              courtAnnotation.roi.y2,
            ]
          : null;
      final strings = AppStrings(config.language);

      final records = <DetectionRecord>[];
      var detectFrameCount = 0;
      var poseSkippedFrames = 0;
      var lastOnCourtPoses = const <PlayerPose>[];
      final poseInterval = config.poseInferenceInterval.clamp(1, 10);
      var lastStatsUpdateFrame = 0;
      final statsIntervalFrames = (fps * 0.5).floor().clamp(1, 30);
      var cachedStats = MatchMovementSnapshot.empty;

      _emit(_state.copyWith(
        status: PipelineStatus.running,
        totalFrames: totalFrames,
        poseSkippedFrames: 0,
        turboMode: config.turboMode,
      ));

      await for (final frameData in frameSource.frameStream) {
        if (_cancelled) break;
        while (_paused && !_cancelled) {
          _resumeCompleter ??= Completer<void>();
          await _resumeCompleter!.future;
        }
        if (_cancelled) break;

        final frameIndex = frameData.frameIndex;
        final rallyStep = rallyDetector.step(
          frame: frameData.precomputedMatchScore == null &&
                  templateImage != null &&
                  frameData.image.bytes.isNotEmpty
              ? frameData.image
              : null,
          overrideMatchScore: frameData.precomputedMatchScore ??
              (templateImage == null ? 1.0 : null),
        );

        if (rallyStep.rallyStarted) {
          playerTracker.startNewRally();
        }
        if (rallyStep.rallyEnded) {
          shuttleTracker.clearTrajectory();
        }

        if (rallyStep.isCourtView) {
          detectFrameCount++;

          final shouldRunPose = (detectFrameCount == 1) ||
              (poseInterval <= 1) ||
              ((detectFrameCount - 1) % poseInterval == 0) ||
              lastOnCourtPoses.isEmpty;

          final Rect2D? ballSearchRoi = config.useDynamicBallRoi
              ? shuttleTracker.predictSearchRoi(
                  frameData.image.width,
                  frameData.image.height,
                )
              : null;

          final bool canRunNativeParallel = shouldRunPose &&
              config.useParallelInference &&
              frameData.image.bytes.isEmpty &&
              poseDetector is YoloPoseDetector &&
              ballDetector is YoloBallDetector &&
              (poseDetector as YoloPoseDetector).session is AndroidOnnxSession &&
              (ballDetector as YoloBallDetector).session is AndroidOnnxSession;

          List<PlayerPose> onCourtPoses;
          List<BallCandidate> ballCandidates;

          if (canRunNativeParallel) {
            final yoloPose = poseDetector as YoloPoseDetector;
            final yoloBall = ballDetector as YoloBallDetector;
            final (poseRes, balls) =
                await AndroidOnnxSession.runParallelPoseAndBall(
              poseSession: yoloPose.session as AndroidOnnxSession,
              ballSession: yoloBall.session as AndroidOnnxSession,
              poseRoi: courtAnnotation.roi,
              boxConfThreshold: yoloPose.boxConfThreshold,
              keypointConfThreshold: config.poseConfThreshold,
              ballConfThreshold: config.ballConfThreshold,
              ballSearchRoi: ballSearchRoi,
            );
            onCourtPoses = playerTracker.filterOnCourtPoses(poseRes.poses);
            lastOnCourtPoses = onCourtPoses;
            ballCandidates = balls;
          } else {
            if (shouldRunPose) {
              final poseRes = await poseDetector.detect(
                frameData.image,
                roi: courtAnnotation.roi,
                confThreshold: config.poseConfThreshold,
              );
              onCourtPoses = playerTracker.filterOnCourtPoses(poseRes.poses);
              lastOnCourtPoses = onCourtPoses;
            } else {
              onCourtPoses = lastOnCourtPoses;
              poseSkippedFrames++;
            }

            ballCandidates = await ballDetector.detect(
              frameData.image,
              roi: ballSearchRoi,
              confThreshold: config.ballConfThreshold,
            );
          }

          final acceptedBall = shuttleTracker.processCandidates(
            ballCandidates,
            roi: courtAnnotation.roi,
          );

          final record = playerTracker.update(
            frameIndex: frameIndex,
            detectFrameCount: detectFrameCount,
            onCourtPoses: onCourtPoses,
            ballImagePosition: acceptedBall,
            rallyId: rallyStep.rallyCount > 0 ? rallyStep.rallyCount : null,
          );
          records.add(record);

          if (frameIndex == 1 ||
              frameIndex - lastStatsUpdateFrame >= statsIntervalFrames) {
            cachedStats = playerTracker.computeMovementStats(
              rallyCount: rallyStep.rallyCount,
            );
            lastStatsUpdateFrame = frameIndex;
          }

          final elapsedSec = sw.elapsedMilliseconds / 1000.0;
          final procFps = elapsedSec > 0 ? frameIndex / elapsedSec : 0.0;
          final eta = (totalFrames != null && procFps > 0)
              ? ((totalFrames - frameIndex) / procFps).clamp(0.0, 86400.0)
              : null;

          final shuttleTraj = shuttleTracker.trajectory;
          final upperImgTraj = playerTracker.imageTrajectory('upper');
          final lowerImgTraj = playerTracker.imageTrajectory('lower');
          final upperCourtTraj = playerTracker.courtTrajectory('upper');
          final lowerCourtTraj = playerTracker.courtTrajectory('lower');

          if (encoderActive) {
            await videoWriter!.writeCurrentFrame(
              timestampSec: frameData.timestampSec,
              overlay: _buildOverlayPayload(
                flatCourtLines: flatCourtLines,
                roiList: roiList,
                poses: onCourtPoses,
                shuttleTraj: shuttleTraj,
                upperImgTraj: upperImgTraj,
                lowerImgTraj: lowerImgTraj,
                upperCourtTraj: upperCourtTraj,
                lowerCourtTraj: lowerCourtTraj,
                stats: cachedStats,
                strings: strings,
              ),
            );
          }

          _emit(_state.copyWith(
            status: PipelineStatus.running,
            processedFrames: frameIndex,
            totalFrames: totalFrames,
            detectFrames: detectFrameCount,
            poseSkippedFrames: poseSkippedFrames,
            turboMode: config.turboMode,
            fpsProcessing: procFps,
            etaSeconds: eta,
            latestStats: cachedStats,
            latestPoses: onCourtPoses,
            shuttleTrajectory: shuttleTraj,
            upperImageTrajectory: upperImgTraj,
            lowerImageTrajectory: lowerImgTraj,
            upperCourtTrajectory: upperCourtTraj,
            lowerCourtTrajectory: lowerCourtTraj,
          ));
        } else {
          if (encoderActive) {
            await videoWriter!.writeCurrentFrame(
              timestampSec: frameData.timestampSec,
              overlay: const {},
            );
          }
          final elapsedSec = sw.elapsedMilliseconds / 1000.0;
          final procFps = elapsedSec > 0 ? frameIndex / elapsedSec : 0.0;
          final eta = (totalFrames != null && procFps > 0)
              ? ((totalFrames - frameIndex) / procFps).clamp(0.0, 86400.0)
              : null;
          _emit(_state.copyWith(
            processedFrames: frameIndex,
            fpsProcessing: procFps,
            etaSeconds: eta,
          ));
        }
      }

      if (_cancelled) {
        if (encoderActive) {
          await videoWriter!.finish();
        }
        return null;
      }

      // 导出阶段：结束视频编码（含音轨合流）+ metadata.json + detections.jsonl + 图表 PNG
      _emit(_state.copyWith(status: PipelineStatus.exporting));

      String? generatedVideoPath;
      if (encoderActive) {
        final finished = await videoWriter!.finish();
        if (finished != null &&
            File(finished).existsSync() &&
            File(finished).lengthSync() > 0) {
          generatedVideoPath = finished;
        }
      }

      final finalStats = playerTracker.computeMovementStats(
        rallyCount: rallyDetector.rallyCount,
      );
      final rallies = RallyDetector.segmentAndSummarizeRallies(
        records,
        fps: fps,
      );
      final shotAnalytics = ShotAnalyticsEngine.analyze(
        records: records,
        courtMapper: courtMapper,
        fps: fps,
      );

      final detectionsPath = p.join(outputDir, 'detections.jsonl');
      final metadataPath = p.join(outputDir, 'metadata.json');
      final shotAnalyticsPath = p.join(outputDir, 'shot_analytics.json');

      await DataExporter.writeDetectionsJsonl(detectionsPath, records);
      await File(shotAnalyticsPath).writeAsString(
        '${const JsonEncoder.withIndent('  ').convert(shotAnalytics.toJson())}\n',
        flush: true,
      );
      await CourtCacheRepository.writeLegacyCourtAnnotationsTxt(
        outputDir,
        courtAnnotation,
      );
      await DataExporter.writeMetadataJson(
        path: metadataPath,
        videoPath: frameSource.sourceLabel,
        videoName: videoName,
        fps: fps,
        totalFrames: totalFrames ?? _state.processedFrames,
        durationSec:
            (totalFrames ?? _state.processedFrames) / (fps > 0 ? fps : 30.0),
        width: frameSource.width,
        height: frameSource.height,
        poseModelName: poseDetector.name,
        ballModelName: ballDetector.name,
        templatePath: templatePath,
        corners: courtAnnotation.corners,
        roi: courtAnnotation.roi,
        midHeight: courtAnnotation.midHeight,
        outputVideoPath:
            generatedVideoPath ?? (config.skipVideoEncoding ? '' : outVideoPath),
        detectionsPath: detectionsPath,
      );

      String? heatmapPath;
      String? scatterPath;
      String? shuttleLandingPath;
      String? landingZonesPath;
      String? hitPointsPath;
      String? playerHitPositionsPath;
      if (config.generatePositionCharts && records.isNotEmpty) {
        final upperPts = records
            .where((r) => r.upperPlayer.court != null)
            .map((r) => r.upperPlayer.court!)
            .toList(growable: false);
        final lowerPts = records
            .where((r) => r.lowerPlayer.court != null)
            .map((r) => r.lowerPlayer.court!)
            .toList(growable: false);

        heatmapPath = p.join(
          outputDir,
          'position_visualizations',
          'heatmaps',
          'match_heatmap.png',
        );
        scatterPath = p.join(
          outputDir,
          'position_visualizations',
          'scatter_plots',
          'match_scatter.png',
        );
        shuttleLandingPath = p.join(
          outputDir,
          'position_visualizations',
          'tactical',
          'shuttle_landing_trajectory.png',
        );
        landingZonesPath = p.join(
          outputDir,
          'position_visualizations',
          'tactical',
          'landing_zone_grid.png',
        );
        hitPointsPath = p.join(
          outputDir,
          'position_visualizations',
          'tactical',
          'hit_points.png',
        );
        playerHitPositionsPath = p.join(
          outputDir,
          'position_visualizations',
          'tactical',
          'player_hit_positions.png',
        );

        await ChartPngExporter.exportHeatmapPng(
          outputPath: heatmapPath,
          upperCourtPoints: upperPts,
          lowerCourtPoints: lowerPts,
        );
        await ChartPngExporter.exportScatterPng(
          outputPath: scatterPath,
          upperCourtPoints: upperPts,
          lowerCourtPoints: lowerPts,
        );
        await ChartPngExporter.exportShuttleLandingPng(
          outputPath: shuttleLandingPath,
          analytics: shotAnalytics,
        );
        await ChartPngExporter.exportLandingZonesPng(
          outputPath: landingZonesPath,
          analytics: shotAnalytics,
        );
        await ChartPngExporter.exportHitPointsPng(
          outputPath: hitPointsPath,
          analytics: shotAnalytics,
        );
        await ChartPngExporter.exportPlayerHitPositionsPng(
          outputPath: playerHitPositionsPath,
          analytics: shotAnalytics,
        );
      }

      sw.stop();
      final result = PipelineRunResult(
        outputDir: outputDir,
        detectionsPath: detectionsPath,
        metadataPath: metadataPath,
        records: records,
        rallies: rallies,
        finalStats: finalStats,
        courtAnnotation: courtAnnotation,
        durationSec:
            (totalFrames ?? _state.processedFrames) / (fps > 0 ? fps : 30.0),
        processingSec: sw.elapsedMilliseconds / 1000.0,
        shotAnalytics: shotAnalytics,
        poseSkippedFrames: poseSkippedFrames,
        turboMode: config.turboMode,
        annotatedVideoPath: generatedVideoPath,
        heatmapPath: heatmapPath,
        scatterPath: scatterPath,
        shuttleLandingPath: shuttleLandingPath,
        landingZonesPath: landingZonesPath,
        hitPointsPath: hitPointsPath,
        playerHitPositionsPath: playerHitPositionsPath,
        shotAnalyticsPath: shotAnalyticsPath,
      );

      _emit(_state.copyWith(
        status: PipelineStatus.completed,
        latestStats: finalStats,
        resultSummary: result,
      ));
      return result;
    } catch (e) {
      _emit(_state.copyWith(
        status: PipelineStatus.error,
        errorMessage: e.toString(),
      ));
      rethrow;
    } finally {
      await frameSource.dispose();
    }
  }

  Map<String, dynamic> _buildOverlayPayload({
    required List<double> flatCourtLines,
    required List<double>? roiList,
    required List<PlayerPose> poses,
    required List<Point2D> shuttleTraj,
    required List<Point2D> upperImgTraj,
    required List<Point2D> lowerImgTraj,
    required List<Point2D> upperCourtTraj,
    required List<Point2D> lowerCourtTraj,
    required MatchMovementSnapshot stats,
    required AppStrings strings,
  }) {
    List<double> flatten(List<Point2D> pts) {
      final out = <double>[];
      for (final pt in pts) {
        out.add(pt.x);
        out.add(pt.y);
      }
      return out;
    }

    final poseList = config.showSkeletons
        ? poses
            .map((p) {
              final kps = <double>[];
              for (final kp in p.keypoints) {
                kps.add(kp.isValid ? kp.x : 0.0);
                kps.add(kp.isValid ? kp.y : 0.0);
              }
              return kps;
            })
            .toList(growable: false)
        : null;

    final unitSpd = strings.t('unit_speed');
    final unitDist = strings.t('unit_distance');
    final hudLines = config.showPlayerStats
        ? <String>[
            '${strings.t('rally')}: ${stats.rallyCount}',
            '[U]${strings.t('upper_player')}: ${stats.upper.currentSpeed.toStringAsFixed(2)} $unitSpd',
            '${strings.t('total_distance')}: ${stats.upper.matchDistance.toStringAsFixed(2)} $unitDist  ${strings.t('max_speed')}: ${stats.upper.matchMaxSpeed.toStringAsFixed(2)}',
            '[L]${strings.t('lower_player')}: ${stats.lower.currentSpeed.toStringAsFixed(2)} $unitSpd',
            '${strings.t('total_distance')}: ${stats.lower.matchDistance.toStringAsFixed(2)} $unitDist  ${strings.t('max_speed')}: ${stats.lower.matchMaxSpeed.toStringAsFixed(2)}',
          ]
        : null;

    return {
      if (flatCourtLines.isNotEmpty) 'courtLines': flatCourtLines,
      if (roiList != null) 'roi': roiList,
      if (poseList != null && poseList.isNotEmpty) 'poses': poseList,
      if (config.showPlayerTrajectories && upperImgTraj.isNotEmpty)
        'upperTraj': flatten(upperImgTraj),
      if (config.showPlayerTrajectories && lowerImgTraj.isNotEmpty)
        'lowerTraj': flatten(lowerImgTraj),
      if (config.showShuttlecockTrajectory && shuttleTraj.isNotEmpty)
        'shuttleTraj': flatten(shuttleTraj),
      'showMiniCourt': config.showCourtTrajectory,
      if (config.showCourtTrajectory && upperCourtTraj.isNotEmpty)
        'upperCourtTraj': flatten(upperCourtTraj),
      if (config.showCourtTrajectory && lowerCourtTraj.isNotEmpty)
        'lowerCourtTraj': flatten(lowerCourtTraj),
      if (hudLines != null) 'hudLines': hudLines,
    };
  }

  Future<void> dispose() async {
    await cancel();
    if (!_stateController.isClosed) {
      await _stateController.close();
    }
  }
}
