import '../../core/i18n/app_strings.dart';

/// 支持的姿态模型后端家族（对标需求文档 2.1.1）。
enum PoseModelFamily {
  yoloPose('yolo-pose', 'YOLO11 Pose'),
  rtmpose('rtmpose', 'RTMPose (Two-Stage)'),
  rtmo('rtmo', 'RTMO (One-Stage)');

  const PoseModelFamily(this.id, this.label);
  final String id;
  final String label;

  static PoseModelFamily fromId(String? id) => PoseModelFamily.values.firstWhere(
        (e) => e.id == id,
        orElse: () => PoseModelFamily.yoloPose,
      );
}

/// 推理精度与速度档位（对标需求文档 2.1.1）。
enum ModelTier {
  lightweight('lightweight'),
  balanced('balanced'),
  performance('performance');

  const ModelTier(this.id);
  final String id;

  static ModelTier fromId(String? id) => ModelTier.values.firstWhere(
        (e) => e.id == id,
        orElse: () => ModelTier.balanced,
      );
}

/// 视频与可视化分析配置。
class AnalysisConfig {
  const AnalysisConfig({
    this.poseFamily = PoseModelFamily.yoloPose,
    this.poseMode = ModelTier.balanced,
    this.language = AppLanguage.zh,
    this.useHardwareAcceleration = true,
    this.keepAudio = true,
    this.showSkeletons = true,
    this.showPlayerTrajectories = true,
    this.showCourtTrajectory = true,
    this.showShuttlecockTrajectory = true,
    this.showPlayerStats = true,
    this.showPoseRoi = true,
    this.showCourtLines = true,
    this.generatePositionCharts = true,
    this.poseConfThreshold = 0.5,
    this.ballConfThreshold = 0.18,
    this.chartDpi = 300,
  });

  final PoseModelFamily poseFamily;
  final ModelTier poseMode;
  final AppLanguage language;
  final bool useHardwareAcceleration;
  final bool keepAudio;
  final bool showSkeletons;
  final bool showPlayerTrajectories;
  final bool showCourtTrajectory;
  final bool showShuttlecockTrajectory;
  final bool showPlayerStats;
  final bool showPoseRoi;
  final bool showCourtLines;
  final bool generatePositionCharts;
  final double poseConfThreshold;
  final double ballConfThreshold;
  final int chartDpi;

  AnalysisConfig copyWith({
    PoseModelFamily? poseFamily,
    ModelTier? poseMode,
    AppLanguage? language,
    bool? useHardwareAcceleration,
    bool? keepAudio,
    bool? showSkeletons,
    bool? showPlayerTrajectories,
    bool? showCourtTrajectory,
    bool? showShuttlecockTrajectory,
    bool? showPlayerStats,
    bool? showPoseRoi,
    bool? showCourtLines,
    bool? generatePositionCharts,
    double? poseConfThreshold,
    double? ballConfThreshold,
    int? chartDpi,
  }) {
    return AnalysisConfig(
      poseFamily: poseFamily ?? this.poseFamily,
      poseMode: poseMode ?? this.poseMode,
      language: language ?? this.language,
      useHardwareAcceleration:
          useHardwareAcceleration ?? this.useHardwareAcceleration,
      keepAudio: keepAudio ?? this.keepAudio,
      showSkeletons: showSkeletons ?? this.showSkeletons,
      showPlayerTrajectories:
          showPlayerTrajectories ?? this.showPlayerTrajectories,
      showCourtTrajectory: showCourtTrajectory ?? this.showCourtTrajectory,
      showShuttlecockTrajectory:
          showShuttlecockTrajectory ?? this.showShuttlecockTrajectory,
      showPlayerStats: showPlayerStats ?? this.showPlayerStats,
      showPoseRoi: showPoseRoi ?? this.showPoseRoi,
      showCourtLines: showCourtLines ?? this.showCourtLines,
      generatePositionCharts:
          generatePositionCharts ?? this.generatePositionCharts,
      poseConfThreshold: poseConfThreshold ?? this.poseConfThreshold,
      ballConfThreshold: ballConfThreshold ?? this.ballConfThreshold,
      chartDpi: chartDpi ?? this.chartDpi,
    );
  }
}
