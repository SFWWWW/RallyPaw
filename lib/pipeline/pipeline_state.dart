import '../domain/models/court_models.dart';
import '../domain/models/detection_record.dart';
import '../domain/models/point2d.dart';
import '../domain/models/pose_models.dart';
import '../domain/models/shot_analytics.dart';

enum PipelineStatus {
  idle,
  initializing,
  running,
  paused,
  exporting,
  completed,
  cancelled,
  error,
}

/// 流水线实时进度与单帧可视化快照（同时驱动离线进度页和未来实时相机预览 HUD）。
class PipelineState {
  const PipelineState({
    this.status = PipelineStatus.idle,
    this.processedFrames = 0,
    this.totalFrames,
    this.detectFrames = 0,
    this.poseSkippedFrames = 0,
    this.turboMode = false,
    this.fpsProcessing = 0.0,
    this.etaSeconds,
    this.latestStats = MatchMovementSnapshot.empty,
    this.latestPoses = const [],
    this.shuttleTrajectory = const [],
    this.upperImageTrajectory = const [],
    this.lowerImageTrajectory = const [],
    this.upperCourtTrajectory = const [],
    this.lowerCourtTrajectory = const [],
    this.errorMessage,
    this.resultSummary,
  });

  final PipelineStatus status;
  final int processedFrames;
  final int? totalFrames;
  final int detectFrames;
  final int poseSkippedFrames;
  final bool turboMode;
  final double fpsProcessing;
  final double? etaSeconds;
  final MatchMovementSnapshot latestStats;
  final List<PlayerPose> latestPoses;
  final List<Point2D> shuttleTrajectory;
  final List<Point2D> upperImageTrajectory;
  final List<Point2D> lowerImageTrajectory;
  final List<Point2D> upperCourtTrajectory;
  final List<Point2D> lowerCourtTrajectory;
  final String? errorMessage;
  final PipelineRunResult? resultSummary;

  double get progress {
    if (totalFrames == null || totalFrames! <= 0) return 0.0;
    return (processedFrames / totalFrames!).clamp(0.0, 1.0);
  }

  PipelineState copyWith({
    PipelineStatus? status,
    int? processedFrames,
    int? totalFrames,
    int? detectFrames,
    int? poseSkippedFrames,
    bool? turboMode,
    double? fpsProcessing,
    double? etaSeconds,
    MatchMovementSnapshot? latestStats,
    List<PlayerPose>? latestPoses,
    List<Point2D>? shuttleTrajectory,
    List<Point2D>? upperImageTrajectory,
    List<Point2D>? lowerImageTrajectory,
    List<Point2D>? upperCourtTrajectory,
    List<Point2D>? lowerCourtTrajectory,
    String? errorMessage,
    PipelineRunResult? resultSummary,
  }) {
    return PipelineState(
      status: status ?? this.status,
      processedFrames: processedFrames ?? this.processedFrames,
      totalFrames: totalFrames ?? this.totalFrames,
      detectFrames: detectFrames ?? this.detectFrames,
      poseSkippedFrames: poseSkippedFrames ?? this.poseSkippedFrames,
      turboMode: turboMode ?? this.turboMode,
      fpsProcessing: fpsProcessing ?? this.fpsProcessing,
      etaSeconds: etaSeconds ?? this.etaSeconds,
      latestStats: latestStats ?? this.latestStats,
      latestPoses: latestPoses ?? this.latestPoses,
      shuttleTrajectory: shuttleTrajectory ?? this.shuttleTrajectory,
      upperImageTrajectory: upperImageTrajectory ?? this.upperImageTrajectory,
      lowerImageTrajectory: lowerImageTrajectory ?? this.lowerImageTrajectory,
      upperCourtTrajectory: upperCourtTrajectory ?? this.upperCourtTrajectory,
      lowerCourtTrajectory: lowerCourtTrajectory ?? this.lowerCourtTrajectory,
      errorMessage: errorMessage ?? this.errorMessage,
      resultSummary: resultSummary ?? this.resultSummary,
    );
  }
}

/// 一次完整分析任务的输出摘要。
class PipelineRunResult {
  const PipelineRunResult({
    required this.outputDir,
    required this.detectionsPath,
    required this.metadataPath,
    required this.records,
    required this.rallies,
    required this.finalStats,
    required this.courtAnnotation,
    required this.durationSec,
    required this.processingSec,
    this.shotAnalytics = ShotAnalyticsSummary.empty,
    this.poseSkippedFrames = 0,
    this.turboMode = false,
    this.annotatedVideoPath,
    this.heatmapPath,
    this.scatterPath,
    this.shuttleLandingPath,
    this.landingZonesPath,
    this.hitPointsPath,
    this.playerHitPositionsPath,
    this.shuttleSpeedPath,
    this.shuttleElevation3DPath,
    this.shotAnalyticsPath,
  });

  final String outputDir;
  final String detectionsPath;
  final String metadataPath;
  final List<DetectionRecord> records;
  final List<RallySegmentStats> rallies;
  final MatchMovementSnapshot finalStats;
  final CourtAnnotation courtAnnotation;
  final double durationSec;
  final double processingSec;
  final ShotAnalyticsSummary shotAnalytics;
  final int poseSkippedFrames;
  final bool turboMode;
  final String? annotatedVideoPath;
  final String? heatmapPath;
  final String? scatterPath;
  final String? shuttleLandingPath;
  final String? landingZonesPath;
  final String? hitPointsPath;
  final String? playerHitPositionsPath;
  final String? shuttleSpeedPath;
  final String? shuttleElevation3DPath;
  final String? shotAnalyticsPath;
}
