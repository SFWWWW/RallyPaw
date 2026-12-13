/// 标准羽毛球场物理尺寸与算法核心常量（与 Python 版 badminton_analysis 保持 1:1 一致）。
class CourtConstants {
  CourtConstants._();

  /// 标准双打场地宽度（米）
  static const double courtWidth = 6.10;

  /// 标准场地总长度（米）
  static const double courtLength = 13.40;

  /// 单打边线距双打边线距离（米）
  static const double singlesMargin = 0.46;

  /// 后发球线距底线距离（米）
  static const double backServiceOffset = 0.76;

  /// 前发球线距球网距离（米）
  static const double serviceLineFromNet = 1.98;

  /// 球网中线 Y 坐标（米）
  static const double netY = courtLength / 2.0;

  /// 标准球网中点高度（米）
  static const double netHeight = 1.524;

  /// 球场外扩球员过滤容差（米）
  static const double playerCourtFilterMargin = 0.75;

  /// 人类最大移动速度上限（m/s）
  static const double maxHumanSpeed = 8.0;

  /// 最小有效移动位移阈值（米，过滤静止抖动）
  static const double minMovementThreshold = 0.05;

  /// 速度计算采样步长（帧）
  static const int speedSampleInterval = 5;

  /// 羽毛球检测过滤与轨迹参数
  static const int shuttleTrajectoryLength = 30;
  static const double shuttleMaxJumpPx = 220.0;
  static const double shuttlePredictionGatePx = 260.0;
  static const int shuttleMaxMissingFrames = 5;
  static const double shuttleRoiPaddingRatio = 0.08;
  static const double shuttleMaxBoxAreaRatio = 0.004;
  static const double shuttleMaxAspectRatio = 4.0;
  static const double shuttleDefaultConf = 0.18;

  /// 回合检测参数
  static const double courtTemplateMatchThreshold = 0.75;
  static const int courtViewFramesThreshold = 5;
  static const int nonCourtFramesThreshold = 5;
  static const int minValidRallyFrames = 150;

  /// 姿态骨架连接（COCO 17 关键点，与 PlayerPoseVisualizer 一致）
  static const List<(int, int)> cocoSkeletonConnections = [
    (5, 6),
    (5, 7),
    (7, 9),
    (6, 8),
    (8, 10),
    (5, 11),
    (6, 12),
    (11, 12),
    (11, 13),
    (13, 15),
    (12, 14),
    (14, 16),
  ];

  /// JSONL / Metadata 协议版本号
  static const String schemaVersion = '1.0';
}
