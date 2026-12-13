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

/// 视频与可视化分析配置（v1.01 新增极速模式与细粒度加速控制）。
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
    this.showShotSpeedBox = true,
    this.showPoseRoi = true,
    this.showCourtLines = true,
    this.generatePositionCharts = true,
    this.poseConfThreshold = 0.5,
    this.ballConfThreshold = 0.18,
    this.chartDpi = 300,
    // v1.01 极速模式加速参数
    this.turboMode = false,
    this.frameStride = 1,
    this.poseInferenceInterval = 1,
    this.useParallelInference = true,
    this.useDynamicBallRoi = true,
    this.skipVideoEncoding = false,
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
  final bool showShotSpeedBox;
  final bool showPoseRoi;
  final bool showCourtLines;
  final bool generatePositionCharts;
  final double poseConfThreshold;
  final double ballConfThreshold;
  final int chartDpi;

  /// v1.01 极速模式总开关：一键启用跳帧推理、双模型并行、动态球 ROI 与可选跳过视频重编码。
  final bool turboMode;

  /// 视频抽帧步长（1 = 全帧 30fps，2 = 隔帧 15fps，3 = 10fps）。
  final int frameStride;

  /// 姿态模型跳帧间隔（1 = 每帧推理，3 = 每 3 帧推理 1 次，中间帧复用/外推姿态，省 67% Pose 算力）。
  final int poseInferenceInterval;

  /// 双模型多核并行推理（Pose 与 Ball 在原生独立线程池同时前向计算）。
  final bool useParallelInference;

  /// 动态局部 ROI 搜球（锁定球轨迹后在预测点附近局部检测，丢失时自动回退整帧）。
  final bool useDynamicBallRoi;

  /// 跳过 H.264 标注视频编码，仅高速输出检测数据、运动统计与热力图/散点图。
  final bool skipVideoEncoding;

  /// 一键应用或退出极速模式预设。
  AnalysisConfig withTurboMode(bool enabled) {
    if (enabled) {
      return copyWith(
        turboMode: true,
        poseMode: ModelTier.lightweight,
        frameStride: 2,
        poseInferenceInterval: 3,
        useParallelInference: true,
        useDynamicBallRoi: true,
        skipVideoEncoding: false,
      );
    }
    return copyWith(
      turboMode: false,
      poseMode: ModelTier.balanced,
      frameStride: 1,
      poseInferenceInterval: 1,
      useParallelInference: true,
      useDynamicBallRoi: false,
      skipVideoEncoding: false,
    );
  }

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
    bool? showShotSpeedBox,
    bool? showPoseRoi,
    bool? showCourtLines,
    bool? generatePositionCharts,
    double? poseConfThreshold,
    double? ballConfThreshold,
    int? chartDpi,
    bool? turboMode,
    int? frameStride,
    int? poseInferenceInterval,
    bool? useParallelInference,
    bool? useDynamicBallRoi,
    bool? skipVideoEncoding,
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
      showShotSpeedBox: showShotSpeedBox ?? this.showShotSpeedBox,
      showPoseRoi: showPoseRoi ?? this.showPoseRoi,
      showCourtLines: showCourtLines ?? this.showCourtLines,
      generatePositionCharts:
          generatePositionCharts ?? this.generatePositionCharts,
      poseConfThreshold: poseConfThreshold ?? this.poseConfThreshold,
      ballConfThreshold: ballConfThreshold ?? this.ballConfThreshold,
      chartDpi: chartDpi ?? this.chartDpi,
      turboMode: turboMode ?? this.turboMode,
      frameStride: frameStride ?? this.frameStride,
      poseInferenceInterval:
          poseInferenceInterval ?? this.poseInferenceInterval,
      useParallelInference: useParallelInference ?? this.useParallelInference,
      useDynamicBallRoi: useDynamicBallRoi ?? this.useDynamicBallRoi,
      skipVideoEncoding: skipVideoEncoding ?? this.skipVideoEncoding,
    );
  }
}
