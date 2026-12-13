import 'dart:convert';
import '../../platform/io.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import '../../platform/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../../core/i18n/app_strings.dart';
import '../../data/inference/desktop_onnx_session.dart';
import '../../data/inference/detectors_impl.dart';
import '../../data/media/android_media_processor.dart';
import '../../data/media/ffmpeg_media_processor.dart';
import '../../data/media/frame_stream_sources.dart';
import '../../data/repositories/court_cache_and_export.dart';
import '../../data/repositories/history_repository_impl.dart';
import '../../data/repositories/model_asset_repository_impl.dart';
import '../../domain/algorithms/court_auto_detector.dart';
import '../../domain/algorithms/court_mapper.dart';
import '../../domain/algorithms/rally_detector.dart';
import '../../domain/algorithms/shot_analytics_engine.dart';
import '../../domain/interfaces/detectors.dart';
import '../../domain/interfaces/frame_stream_source.dart';
import '../../domain/interfaces/media_and_history.dart';
import '../../domain/interfaces/model_asset_repository.dart';
import '../../domain/interfaces/onnx_session.dart';
import '../../domain/models/analysis_config.dart';
import '../../domain/models/analysis_history.dart';
import '../../domain/models/court_models.dart';
import '../../domain/models/detection_record.dart';
import '../../domain/models/frame_data.dart';
import '../../domain/models/point2d.dart';
import '../../domain/models/shot_analytics.dart';
import '../../pipeline/analysis_pipeline.dart';
import '../../pipeline/pipeline_state.dart';

/// 全局语言状态（运行时即时切换中/英/日）。
final appLanguageProvider = StateProvider<AppLanguage>((ref) => AppLanguage.zh);

final appStringsProvider = Provider<AppStrings>((ref) {
  return AppStrings(ref.watch(appLanguageProvider));
});

/// 全局主题模式（默认深色，支持浅色/跟随系统）。
final themeModeProvider = StateProvider<ThemeMode>((ref) => ThemeMode.dark);

/// 核心服务依赖注入
final modelAssetRepoProvider = Provider<ModelAssetRepository>(
  (ref) => ModelAssetRepositoryImpl(),
);

final mediaProcessorProvider = Provider<MediaProcessor>(
  (ref) => Platform.isAndroid
      ? AndroidMediaProcessor()
      : FfmpegMediaProcessor(),
);

final historyRepoProvider = Provider<HistoryRepository>(
  (ref) => HistoryRepositoryImpl(),
);

final courtAutoDetectorProvider = Provider<CourtAutoDetector>(
  (ref) => CourtAutoDetector(),
);

/// 模型资产列表
final modelListProvider = FutureProvider<List<ModelAssetDescriptor>>((ref) {
  return ref.watch(modelAssetRepoProvider).listModels();
});

/// 分析历史列表管理
class HistoryNotifier extends StateNotifier<AsyncValue<List<AnalysisHistoryItem>>> {
  HistoryNotifier(this._repo) : super(const AsyncValue.loading()) {
    refresh();
  }

  final HistoryRepository _repo;

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    try {
      final items = await _repo.getAll();
      state = AsyncValue.data(items);
    } catch (e, st) {
      state = AsyncValue.error(e, st);
    }
  }

  Future<void> addOrUpdate(AnalysisHistoryItem item) async {
    await _repo.upsert(item);
    await refresh();
  }

  Future<void> delete(String id) async {
    await _repo.deleteById(id);
    await refresh();
  }
}

final historyListProvider =
    StateNotifierProvider<HistoryNotifier, AsyncValue<List<AnalysisHistoryItem>>>(
  (ref) => HistoryNotifier(ref.watch(historyRepoProvider)),
);

/// 当前新建分析向导的工作流草稿状态。
class WorkflowDraft {
  const WorkflowDraft({
    this.videoPath,
    this.videoMeta,
    this.templateImagePath,
    this.templateFrame,
    this.templatePreviewBytes,
    this.courtAnnotation,
    this.config = const AnalysisConfig(),
  });

  final String? videoPath;
  final VideoMetadataInfo? videoMeta;
  final String? templateImagePath;
  final FrameImage? templateFrame;
  final List<int>? templatePreviewBytes;
  final CourtAnnotation? courtAnnotation;
  final AnalysisConfig config;

  WorkflowDraft copyWith({
    String? videoPath,
    VideoMetadataInfo? videoMeta,
    String? templateImagePath,
    FrameImage? templateFrame,
    List<int>? templatePreviewBytes,
    CourtAnnotation? courtAnnotation,
    AnalysisConfig? config,
  }) {
    return WorkflowDraft(
      videoPath: videoPath ?? this.videoPath,
      videoMeta: videoMeta ?? this.videoMeta,
      templateImagePath: templateImagePath ?? this.templateImagePath,
      templateFrame: templateFrame ?? this.templateFrame,
      templatePreviewBytes: templatePreviewBytes ?? this.templatePreviewBytes,
      courtAnnotation: courtAnnotation ?? this.courtAnnotation,
      config: config ?? this.config,
    );
  }
}

final workflowDraftProvider =
    StateProvider<WorkflowDraft>((ref) => const WorkflowDraft());

/// 最近一次或选中的查看结果。
final activeResultProvider = StateProvider<PipelineRunResult?>((ref) => null);

/// 流水线控制器（驱动进度页与实时暂停/恢复/取消）。
class PipelineController extends StateNotifier<PipelineState> {
  PipelineController(this._ref) : super(const PipelineState());

  final Ref _ref;
  AnalysisPipeline? _activePipeline;

  Future<void> startOfflineAnalysis() async {
    final draft = _ref.read(workflowDraftProvider);
    final videoPath = draft.videoPath;
    final court = draft.courtAnnotation;
    if (videoPath == null || court == null) {
      state = state.copyWith(
        status: PipelineStatus.error,
        errorMessage: 'Missing video or court annotation.',
      );
      return;
    }

    try {
      state = PipelineState(
        status: PipelineStatus.initializing,
        turboMode: draft.config.turboMode,
      );

      final modelRepo = _ref.read(modelAssetRepoProvider);
      final mediaProcessor = _ref.read(mediaProcessorProvider);

      // 根据配置解析方案 A 内置模型或方案 B 已下载模型路径
      final ballModelPath =
          await modelRepo.resolveLocalModelPath('yolo-ball_balanced_ball');

      final providerPref = draft.config.useHardwareAcceleration
          ? ExecutionProviderPreference.gpuOrNpu
          : ExecutionProviderPreference.cpu;

      // 开启双模型并行时每个 Session 分配 2 线程，避免两个模型在移动端 CPU 上互相争抢核心
      final int? parallelThreads =
          draft.config.useParallelInference ? 2 : null;

      final PoseDetector poseDetector;
      if (draft.config.poseFamily == PoseModelFamily.rtmpose &&
          await modelRepo.isModelReady('rtmpose_balanced_pose') &&
          await modelRepo.isModelReady('rtmpose_balanced_person_det')) {
        final detPath =
            await modelRepo.resolveLocalModelPath('rtmpose_balanced_person_det');
        final posePath =
            await modelRepo.resolveLocalModelPath('rtmpose_balanced_pose');
        poseDetector = RtmPoseDetector(
          detModelPath: detPath,
          poseModelPath: posePath,
          detSession: createDefaultOnnxSession(
            defaultOutputName: 'dets',
            intraOpThreads: parallelThreads,
          ),
          poseSession: createDefaultOnnxSession(
            defaultOutputName: 'simcc_x',
            intraOpThreads: parallelThreads,
          ),
          provider: providerPref,
        );
      } else {
        final yoloPosePath = await modelRepo
            .resolveLocalModelPath('yolo-pose_lightweight_pose');
        poseDetector = YoloPoseDetector(
          modelPath: yoloPosePath,
          session: createDefaultOnnxSession(intraOpThreads: parallelThreads),
          provider: providerPref,
        );
      }

      final ballDetector = YoloBallDetector(
        modelPath: ballModelPath,
        session: createDefaultOnnxSession(intraOpThreads: parallelThreads),
        provider: providerPref,
      );

      final baseDir = await getApplicationSupportDirectory();
      final runId = const Uuid().v4().substring(0, 8);
      final videoName = p.basenameWithoutExtension(videoPath);
      final outDir =
          p.join(baseDir.path, 'outputs', '${videoName}_$runId');

      final frameStep = draft.config.frameStride.clamp(1, 4);
      final FrameStreamSource frameSource =
          mediaProcessor is AndroidMediaProcessor
              ? AndroidVideoFileStreamSource(
                  videoPath: videoPath,
                  mediaProcessor: mediaProcessor,
                  templateImage: draft.templateFrame,
                  maxSide: 640,
                  frameStep: frameStep,
                )
              : VideoFileStreamSource(
                  videoPath: videoPath,
                  mediaProcessor: mediaProcessor,
                );

      // 预先打开顺序解码器以获取实际输出分辨率，并按比例精准对齐球场四角与 ROI
      CourtAnnotation effectiveCourt = court;
      if (mediaProcessor is AndroidMediaProcessor) {
        await frameSource.initialize();
        if (frameSource.width > 0 &&
            frameSource.height > 0 &&
            (frameSource.width != court.imageWidth ||
                frameSource.height != court.imageHeight) &&
            court.imageWidth > 0 &&
            court.imageHeight > 0) {
          final sx = frameSource.width / court.imageWidth;
          final sy = frameSource.height / court.imageHeight;
          final scaledCorners = court.corners.scale(sx, sy);
          final scaledRoi = CourtMapper.computeExpandedRoi(
            scaledCorners,
            frameSource.width,
            frameSource.height,
          );
          final scaledMid = CourtMapper(scaledCorners).midHeight;
          effectiveCourt = CourtAnnotation(
            corners: scaledCorners,
            roi: scaledRoi,
            midHeight: scaledMid,
            imageWidth: frameSource.width,
            imageHeight: frameSource.height,
            videoHash: court.videoHash,
          );
        }
      }

      final pipeline = AnalysisPipeline(
        frameSource: frameSource,
        poseDetector: poseDetector,
        ballDetector: ballDetector,
        courtAnnotation: effectiveCourt,
        config: draft.config.copyWith(
          language: _ref.read(appLanguageProvider),
        ),
        outputDir: outDir,
        templateImage: draft.templateFrame,
        templatePath: draft.templateImagePath,
        videoWriter:
            (mediaProcessor is AndroidMediaProcessor &&
                    !draft.config.skipVideoEncoding)
                ? AndroidAnnotatedVideoWriter()
                : null,
        audioSourcePath: videoPath,
      );
      _activePipeline = pipeline;

      final sub = pipeline.stateStream.listen((next) {
        state = next;
      });

      final result = await pipeline.run();
      await sub.cancel();

      if (result != null) {
        _ref.read(activeResultProvider.notifier).state = result;
        final historyItem = AnalysisHistoryItem(
          id: runId,
          videoName: videoName,
          videoPath: videoPath,
          outputDir: outDir,
          createdAt: DateTime.now(),
          durationSec: result.durationSec,
          fps: draft.videoMeta?.fps ?? 30.0,
          totalFrames: draft.videoMeta?.totalFrames ?? result.records.length,
          rallyCount: result.finalStats.rallyCount,
          poseFamily: draft.config.poseFamily.label,
          annotatedVideoPath: result.annotatedVideoPath,
          detectionsPath: result.detectionsPath,
          metadataPath: result.metadataPath,
          heatmapPath: result.heatmapPath,
          scatterPath: result.scatterPath,
          shuttleLandingPath: result.shuttleLandingPath,
          landingZonesPath: result.landingZonesPath,
          hitPointsPath: result.hitPointsPath,
          playerHitPositionsPath: result.playerHitPositionsPath,
          shuttleSpeedPath: result.shuttleSpeedPath,
          shuttleElevation3DPath: result.shuttleElevation3DPath,
          shotAnalyticsPath: result.shotAnalyticsPath,
          upperTotalDistance: result.finalStats.upper.matchDistance,
          lowerTotalDistance: result.finalStats.lower.matchDistance,
          upperMaxSpeed: result.finalStats.upper.matchMaxSpeed,
          lowerMaxSpeed: result.finalStats.lower.matchMaxSpeed,
        );
        await _ref.read(historyListProvider.notifier).addOrUpdate(historyItem);
      }

      await poseDetector.dispose();
      await ballDetector.dispose();
      _activePipeline = null;
    } catch (e) {
      state = state.copyWith(
        status: PipelineStatus.error,
        errorMessage: e.toString(),
      );
    }
  }

  Future<void> pause() async => _activePipeline?.pause();
  Future<void> resume() async => _activePipeline?.resume();
  Future<void> cancel() async => _activePipeline?.cancel();
  void reset() => state = const PipelineState();
}

final pipelineControllerProvider =
    StateNotifierProvider<PipelineController, PipelineState>(
  (ref) => PipelineController(ref),
);

/// 辅助函数：加载历史记录的 detections.jsonl 与 metadata.json，并即时重算 v1.02 击球与落点统计。
Future<PipelineRunResult> loadHistoryAsResult(AnalysisHistoryItem item) async {
  final records = item.detectionsPath != null && File(item.detectionsPath!).existsSync()
      ? await DataExporter.readDetectionsJsonl(item.detectionsPath!)
      : const <DetectionRecord>[];
  final rallies =
      RallyDetector.segmentAndSummarizeRallies(records, fps: item.fps);

  CourtAnnotation court = const CourtAnnotation(
    corners: CourtCorners(
      topLeft: Point2D(0, 0),
      topRight: Point2D(100, 0),
      bottomRight: Point2D(100, 100),
      bottomLeft: Point2D(0, 100),
    ),
    roi: Rect2D(x1: 0, y1: 0, x2: 100, y2: 100),
    midHeight: 50,
    imageWidth: 100,
    imageHeight: 100,
  );

  var hasRealCourt = false;
  if (item.metadataPath != null && File(item.metadataPath!).existsSync()) {
    try {
      final meta = jsonDecode(await File(item.metadataPath!).readAsString())
          as Map<String, dynamic>;
      final courtMap = meta['court'] as Map<String, dynamic>?;
      final videoMap = meta['video'] as Map<String, dynamic>?;
      final rawCorners = courtMap?['corners'] as List<dynamic>?;
      if (rawCorners != null && rawCorners.length == 4) {
        final pts = rawCorners
            .map((e) => Point2D.fromList(e as List<dynamic>))
            .toList(growable: false);
        final corners = CourtCorners.fromList(pts);
        final w = (videoMap?['width'] as num?)?.toInt() ?? 640;
        final h = (videoMap?['height'] as num?)?.toInt() ?? 360;
        final mid = (courtMap?['mid_height'] as num?)?.toInt() ??
            CourtMapper(corners).midHeight;
        court = CourtAnnotation(
          corners: corners,
          roi: CourtMapper.computeExpandedRoi(corners, w, h),
          midHeight: mid,
          imageWidth: w,
          imageHeight: h,
        );
        hasRealCourt = true;
      }
    } catch (_) {}
  }

  final shotAnalytics = (hasRealCourt && records.isNotEmpty)
      ? ShotAnalyticsEngine.analyze(
          records: records,
          courtMapper: CourtMapper(court.corners),
          fps: item.fps,
          imageWidth: court.imageWidth,
          imageHeight: court.imageHeight,
        )
      : ShotAnalyticsSummary.empty;

  return PipelineRunResult(
    outputDir: item.outputDir,
    detectionsPath: item.detectionsPath ?? '',
    metadataPath: item.metadataPath ?? '',
    records: records,
    rallies: rallies,
    finalStats: MatchMovementSnapshot(
      upper: PlayerMovementStats(
        matchDistance: item.upperTotalDistance,
        matchMaxSpeed: item.upperMaxSpeed,
      ),
      lower: PlayerMovementStats(
        matchDistance: item.lowerTotalDistance,
        matchMaxSpeed: item.lowerMaxSpeed,
      ),
      rallyCount: item.rallyCount,
    ),
    courtAnnotation: court,
    durationSec: item.durationSec,
    processingSec: 0,
    shotAnalytics: shotAnalytics,
    annotatedVideoPath: item.annotatedVideoPath,
    heatmapPath: item.heatmapPath,
    scatterPath: item.scatterPath,
    shuttleLandingPath: item.shuttleLandingPath,
    landingZonesPath: item.landingZonesPath,
    hitPointsPath: item.hitPointsPath,
    playerHitPositionsPath: item.playerHitPositionsPath,
    shuttleSpeedPath: item.shuttleSpeedPath,
    shuttleElevation3DPath: item.shuttleElevation3DPath,
    shotAnalyticsPath: item.shotAnalyticsPath,
  );
}
