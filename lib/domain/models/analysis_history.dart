/// 分析历史记录持久化实体（存储在 SQLite / JSON 仓储中）。
class AnalysisHistoryItem {
  const AnalysisHistoryItem({
    required this.id,
    required this.videoName,
    required this.videoPath,
    required this.outputDir,
    required this.createdAt,
    required this.durationSec,
    required this.fps,
    required this.totalFrames,
    required this.rallyCount,
    required this.poseFamily,
    this.annotatedVideoPath,
    this.detectionsPath,
    this.metadataPath,
    this.heatmapPath,
    this.scatterPath,
    this.shuttleLandingPath,
    this.landingZonesPath,
    this.hitPointsPath,
    this.playerHitPositionsPath,
    this.shuttleSpeedPath,
    this.shuttleElevation3DPath,
    this.shotAnalyticsPath,
    this.thumbnailPath,
    this.upperTotalDistance = 0.0,
    this.lowerTotalDistance = 0.0,
    this.upperMaxSpeed = 0.0,
    this.lowerMaxSpeed = 0.0,
  });

  final String id;
  final String videoName;
  final String videoPath;
  final String outputDir;
  final DateTime createdAt;
  final double durationSec;
  final double fps;
  final int totalFrames;
  final int rallyCount;
  final String poseFamily;
  final String? annotatedVideoPath;
  final String? detectionsPath;
  final String? metadataPath;
  final String? heatmapPath;
  final String? scatterPath;
  final String? shuttleLandingPath;
  final String? landingZonesPath;
  final String? hitPointsPath;
  final String? playerHitPositionsPath;
  final String? shuttleSpeedPath;
  final String? shuttleElevation3DPath;
  final String? shotAnalyticsPath;
  final String? thumbnailPath;
  final double upperTotalDistance;
  final double lowerTotalDistance;
  final double upperMaxSpeed;
  final double lowerMaxSpeed;

  Map<String, dynamic> toMap() => {
        'id': id,
        'video_name': videoName,
        'video_path': videoPath,
        'output_dir': outputDir,
        'created_at': createdAt.toIso8601String(),
        'duration_sec': durationSec,
        'fps': fps,
        'total_frames': totalFrames,
        'rally_count': rallyCount,
        'pose_family': poseFamily,
        'annotated_video_path': annotatedVideoPath,
        'detections_path': detectionsPath,
        'metadata_path': metadataPath,
        'heatmap_path': heatmapPath,
        'scatter_path': scatterPath,
        'shuttle_landing_path': shuttleLandingPath,
        'landing_zones_path': landingZonesPath,
        'hit_points_path': hitPointsPath,
        'player_hit_positions_path': playerHitPositionsPath,
        'shuttle_speed_path': shuttleSpeedPath,
        'shuttle_elevation_3d_path': shuttleElevation3DPath,
        'shot_analytics_path': shotAnalyticsPath,
        'thumbnail_path': thumbnailPath,
        'upper_total_distance': upperTotalDistance,
        'lower_total_distance': lowerTotalDistance,
        'upper_max_speed': upperMaxSpeed,
        'lower_max_speed': lowerMaxSpeed,
      };

  factory AnalysisHistoryItem.fromMap(Map<String, dynamic> map) {
    return AnalysisHistoryItem(
      id: map['id'] as String,
      videoName: map['video_name'] as String,
      videoPath: map['video_path'] as String,
      outputDir: map['output_dir'] as String,
      createdAt: DateTime.parse(map['created_at'] as String),
      durationSec: (map['duration_sec'] as num).toDouble(),
      fps: (map['fps'] as num).toDouble(),
      totalFrames: (map['total_frames'] as num).toInt(),
      rallyCount: (map['rally_count'] as num).toInt(),
      poseFamily: map['pose_family'] as String,
      annotatedVideoPath: map['annotated_video_path'] as String?,
      detectionsPath: map['detections_path'] as String?,
      metadataPath: map['metadata_path'] as String?,
      heatmapPath: map['heatmap_path'] as String?,
      scatterPath: map['scatter_path'] as String?,
      shuttleLandingPath: map['shuttle_landing_path'] as String?,
      landingZonesPath: map['landing_zones_path'] as String?,
      hitPointsPath: map['hit_points_path'] as String?,
      playerHitPositionsPath: map['player_hit_positions_path'] as String?,
      shuttleSpeedPath: map['shuttle_speed_path'] as String?,
      shuttleElevation3DPath: map['shuttle_elevation_3d_path'] as String?,
      shotAnalyticsPath: map['shot_analytics_path'] as String?,
      thumbnailPath: map['thumbnail_path'] as String?,
      upperTotalDistance: (map['upper_total_distance'] as num?)?.toDouble() ?? 0.0,
      lowerTotalDistance: (map['lower_total_distance'] as num?)?.toDouble() ?? 0.0,
      upperMaxSpeed: (map['upper_max_speed'] as num?)?.toDouble() ?? 0.0,
      lowerMaxSpeed: (map['lower_max_speed'] as num?)?.toDouble() ?? 0.0,
    );
  }
}
