import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import '../platform/io.dart';

import 'package:path/path.dart' as p;

import '../core/constants/court_constants.dart';
import '../core/i18n/app_strings.dart';
import '../data/inference/android_onnx_session.dart';
import '../data/inference/detectors_impl.dart';
import '../data/media/android_media_processor.dart';
import '../data/repositories/court_cache_and_export.dart';
import '../data/visualization/chart_png_exporter.dart';
import '../domain/algorithms/court_mapper.dart';
import '../domain/algorithms/online_shot_speed_estimator.dart';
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
import '../domain/models/shot_analytics.dart';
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
      final onlineSpeed = OnlineShotSpeedEstimator(courtMapper: courtMapper);
      final rallyDetector = RallyDetector();
      if (templateImage != null) {
        rallyDetector.setTemplate(templateImage!);
      }

      // 离线本地视频采用「两阶段精确渲染」：Phase 1 仅做 AI 推理与缓存轻元数据，
      // 待 ShotAnalyticsEngine 完成整场二次空气阻力物理反演后，Phase 2 再高速重开硬件解码器渲染 MP4，
      // 从而让视频左下角击球球速框与轨迹图层检查器、统计卡片 100% 同源一致、零 30km/h 伪值。
      final AndroidVideoFileStreamSource? twoPhaseVideoSource =
          !config.skipVideoEncoding &&
                  videoWriter != null &&
                  !frameSource.isRealtime &&
                  frameSource is AndroidVideoFileStreamSource &&
                  frameSource.width > 0 &&
                  frameSource.height > 0
              ? frameSource as AndroidVideoFileStreamSource
              : null;
      final useTwoPhaseVideoRender = twoPhaseVideoSource != null;
      final renderMetaByFrame = <int, _FrameRenderMeta>{};

      // 实时流或非两阶段视频源沿用单阶段在线编码
      var encoderActive = false;
      if (!useTwoPhaseVideoRender &&
          !config.skipVideoEncoding &&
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
      final posesByFrame = <int, List<PlayerPose>>{};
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
          onlineSpeed.resetRally();
        }
        if (rallyStep.rallyEnded) {
          shuttleTracker.clearTrajectory();
          onlineSpeed.resetRally();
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
          if (onCourtPoses.isNotEmpty) {
            posesByFrame[frameIndex] = onCourtPoses;
          }

          final speedSnap = encoderActive
              ? onlineSpeed.update(
                  frameIndex: frameIndex,
                  timeSec: frameData.timestampSec,
                  ballImage: acceptedBall,
                  upperFoot: record.upperPlayer.image,
                  lowerFoot: record.lowerPlayer.image,
                )
              : OnlineShotSpeedSnapshot.empty;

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

          if (useTwoPhaseVideoRender) {
            renderMetaByFrame[frameIndex] = _FrameRenderMeta(
              isCourtView: true,
              rallyId: record.rallyId,
              shuttleTrailCleared: rallyStep.rallyEnded,
              poses: config.showSkeletons ? onCourtPoses : const [],
              stats: cachedStats,
              ballImage: record.shuttlecockImage,
              upperImg: record.upperPlayer.image,
              lowerImg: record.lowerPlayer.image,
              upperCourt: record.upperPlayer.court,
              lowerCourt: record.lowerPlayer.court,
            );
          }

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
                launchSpeedKmh: speedSnap.launchSpeedKmh,
                hitter: speedSnap.hitter,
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
          if (useTwoPhaseVideoRender) {
            renderMetaByFrame[frameIndex] = _FrameRenderMeta(
              isCourtView: false,
              shuttleTrailCleared: rallyStep.rallyEnded,
              stats: cachedStats,
            );
          }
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
        imageWidth: frameSource.width,
        imageHeight: frameSource.height,
        posesByFrame: posesByFrame,
      );

      // Phase 2（离线视频精确渲染 Pass）：使用 ShotAnalyticsEngine 的唯一真源初速重渲染硬件 H.264 视频
      if (twoPhaseVideoSource != null && !_cancelled) {
        final rendered = await _renderAnnotatedVideoPass(
          videoSource: twoPhaseVideoSource,
          outVideoPath: outVideoPath,
          fps: fps,
          flatCourtLines: flatCourtLines,
          roiList: roiList,
          renderMetaByFrame: renderMetaByFrame,
          shotAnalytics: shotAnalytics,
          strings: strings,
        );
        if (rendered != null) {
          generatedVideoPath = rendered;
        }
        if (_cancelled) {
          return null;
        }
      }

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
      String? shuttleSpeedPath;
      String? shuttleElevation3DPath;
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
        shuttleSpeedPath = p.join(
          outputDir,
          'position_visualizations',
          'tactical',
          'shuttle_speed_profile.png',
        );
        shuttleElevation3DPath = p.join(
          outputDir,
          'position_visualizations',
          'tactical',
          'shuttle_3d_elevation.png',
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
        await ChartPngExporter.exportShuttleSpeedPng(
          outputPath: shuttleSpeedPath,
          analytics: shotAnalytics,
        );
        await ChartPngExporter.exportSideElevation3DPng(
          outputPath: shuttleElevation3DPath,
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
        shuttleSpeedPath: shuttleSpeedPath,
        shuttleElevation3DPath: shuttleElevation3DPath,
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

  Future<String?> _renderAnnotatedVideoPass({
    required AndroidVideoFileStreamSource videoSource,
    required String outVideoPath,
    required double fps,
    required List<double> flatCourtLines,
    required List<double>? roiList,
    required Map<int, _FrameRenderMeta> renderMetaByFrame,
    required ShotAnalyticsSummary shotAnalytics,
    required AppStrings strings,
  }) async {
    final writer = videoWriter;
    if (writer == null) return null;

    var writerStarted = false;
    var decoderOpened = false;
    String? renderedPath;
    try {
      await writer.start(
        outputPath: outVideoPath,
        width: videoSource.width,
        height: videoSource.height,
        fps: fps,
        audioSourcePath: config.keepAudio ? audioSourcePath : null,
      );
      writerStarted = true;

      await videoSource.mediaProcessor.openSequentialDecoder(
        videoPath: videoSource.videoPath,
        maxSide: videoSource.maxSide,
        frameStep: videoSource.frameStep,
      );
      decoderOpened = true;

      final shuttleQ = Queue<Point2D>();
      final upperImgQ = Queue<Point2D>();
      final lowerImgQ = Queue<Point2D>();
      final upperCourtQ = Queue<Point2D>();
      final lowerCourtQ = Queue<Point2D>();

      void pushLimited(Queue<Point2D> q, Point2D? pt, int maxLen) {
        if (pt == null) return;
        if (q.length >= maxLen) q.removeFirst();
        q.addLast(pt);
      }

      while (!_cancelled) {
        while (_paused && !_cancelled) {
          _resumeCompleter ??= Completer<void>();
          await _resumeCompleter!.future;
        }
        if (_cancelled) break;

        final map = await videoSource.mediaProcessor.readNextFrame(
          includeRgb: false,
        );
        if (map == null) break;

        final frameIdx = (map['frameIndex'] as num).toInt();
        final ts = (map['timestampSec'] as num).toDouble();
        final meta = renderMetaByFrame[frameIdx];

        if (meta == null || !meta.isCourtView) {
          if (meta?.shuttleTrailCleared == true) {
            shuttleQ.clear();
          }
          await writer.writeCurrentFrame(
            timestampSec: ts,
            overlay: const {},
          );
          continue;
        }

        if (meta.shuttleTrailCleared) {
          shuttleQ.clear();
        }
        pushLimited(
          shuttleQ,
          meta.ballImage,
          CourtConstants.shuttleTrajectoryLength,
        );
        pushLimited(upperImgQ, meta.upperImg, 50);
        pushLimited(lowerImgQ, meta.lowerImg, 50);
        pushLimited(upperCourtQ, meta.upperCourt, 50);
        pushLimited(lowerCourtQ, meta.lowerCourt, 50);

        final activeShot = shotAnalytics.activeSpeedSegmentAtFrame(
          frameIdx,
          rallyId: meta.rallyId,
        );

        await writer.writeCurrentFrame(
          timestampSec: ts,
          overlay: _buildOverlayPayload(
            flatCourtLines: flatCourtLines,
            roiList: roiList,
            poses: meta.poses,
            shuttleTraj: List<Point2D>.unmodifiable(shuttleQ),
            upperImgTraj: List<Point2D>.unmodifiable(upperImgQ),
            lowerImgTraj: List<Point2D>.unmodifiable(lowerImgQ),
            upperCourtTraj: List<Point2D>.unmodifiable(upperCourtQ),
            lowerCourtTraj: List<Point2D>.unmodifiable(lowerCourtQ),
            stats: meta.stats,
            launchSpeedKmh: activeShot?.estimatedLaunchSpeedKmh,
            hitter: activeShot?.hitter,
            shotType: activeShot?.shotType,
            strings: strings,
          ),
        );
      }

      if (decoderOpened) {
        await videoSource.mediaProcessor.closeSequentialDecoder();
        decoderOpened = false;
      }
      if (writerStarted) {
        final finished = await writer.finish();
        writerStarted = false;
        if (!_cancelled &&
            finished != null &&
            File(finished).existsSync() &&
            File(finished).lengthSync() > 0) {
          renderedPath = finished;
        }
      }
      return renderedPath;
    } catch (_) {
      // 保持与单阶段一致的容错：若硬件重编码失败，不中断 JSON/PNG 成果导出
      return null;
    } finally {
      if (decoderOpened) {
        await videoSource.mediaProcessor.closeSequentialDecoder();
      }
      if (writerStarted) {
        try {
          await writer.finish();
        } catch (_) {}
      }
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
    double? launchSpeedKmh,
    PlayerSide? hitter,
    ShotType? shotType,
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

    final hitterBase = switch (hitter) {
      PlayerSide.upper => strings.t('upper_player'),
      PlayerSide.lower => strings.t('lower_player'),
      null => '',
    };
    final shotLabel = shotType != null ? strings.shortLabel(shotType.i18nKey) : '';
    final hitterLabel = hitterBase.isEmpty
        ? ''
        : (shotLabel.isNotEmpty ? '$hitterBase · $shotLabel' : hitterBase);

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
      if (config.showShotSpeedBox)
        'shotSpeedBox': {
          'title': strings.t('hud_shot_speed'),
          'speedText': launchSpeedKmh != null
              ? '${launchSpeedKmh.round()} km/h'
              : '-- km/h',
          'hitterSide': hitter?.id ?? '',
          'hitterLabel': hitterLabel,
          'hasSpeed': launchSpeedKmh != null,
        },
    };
  }

  Future<void> dispose() async {
    await cancel();
    if (!_stateController.isClosed) {
      await _stateController.close();
    }
  }
}

/// Phase 1 保留给 Phase 2 硬件渲染的轻量逐帧元数据（~200 字节/帧）。
class _FrameRenderMeta {
  const _FrameRenderMeta({
    required this.isCourtView,
    required this.shuttleTrailCleared,
    required this.stats,
    this.rallyId,
    this.poses = const [],
    this.ballImage,
    this.upperImg,
    this.lowerImg,
    this.upperCourt,
    this.lowerCourt,
  });

  final bool isCourtView;
  final int? rallyId;
  final bool shuttleTrailCleared;
  final List<PlayerPose> poses;
  final MatchMovementSnapshot stats;
  final Point2D? ballImage;
  final Point2D? upperImg;
  final Point2D? lowerImg;
  final Point2D? upperCourt;
  final Point2D? lowerCourt;
}
