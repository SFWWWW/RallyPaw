import 'point2d.dart';

/// 球场四角点（严格顺序：左上、右上、右下、左下）。
class CourtCorners {
  const CourtCorners({
    required this.topLeft,
    required this.topRight,
    required this.bottomRight,
    required this.bottomLeft,
  });

  final Point2D topLeft;
  final Point2D topRight;
  final Point2D bottomRight;
  final Point2D bottomLeft;

  List<Point2D> get asList => [topLeft, topRight, bottomRight, bottomLeft];

  CourtCorners scale(double sx, double sy) => CourtCorners(
        topLeft: topLeft.scale(sx, sy),
        topRight: topRight.scale(sx, sy),
        bottomRight: bottomRight.scale(sx, sy),
        bottomLeft: bottomLeft.scale(sx, sy),
      );

  List<List<int>> toIntPairs() => asList
      .map((p) => [p.x.round(), p.y.round()])
      .toList(growable: false);

  factory CourtCorners.fromList(List<Point2D> points) {
    assert(points.length == 4, 'CourtCorners requires exactly 4 points');
    return CourtCorners(
      topLeft: points[0],
      topRight: points[1],
      bottomRight: points[2],
      bottomLeft: points[3],
    );
  }

  factory CourtCorners.fromJsonList(List<dynamic> list) {
    final pts = list.map((e) => Point2D.fromList(e as List<dynamic>)).toList();
    return CourtCorners.fromList(pts);
  }
}

/// 带权重的一条标准球场投影线段。
class ProjectedCourtLine {
  const ProjectedCourtLine({
    required this.start,
    required this.end,
    required this.weight,
    this.isNet = false,
  });

  final Point2D start;
  final Point2D end;
  final double weight;
  final bool isNet;
}

/// 球场自动检测的评分与调试结果。
class CourtDetectionResult {
  const CourtDetectionResult({
    required this.corners,
    required this.roi,
    required this.midHeight,
    required this.score,
    required this.details,
    this.isAutoDetected = true,
  });

  final CourtCorners? corners;
  final Rect2D? roi;
  final int? midHeight;
  final double? score;
  final Map<String, dynamic> details;
  final bool isAutoDetected;

  bool get isSuccess => corners != null;
}

/// 球场标注缓存记录（兼容 court_annotations.txt 与视频哈希绑定）。
class CourtAnnotation {
  const CourtAnnotation({
    required this.corners,
    required this.roi,
    required this.midHeight,
    required this.imageWidth,
    required this.imageHeight,
    this.videoHash,
  });

  final CourtCorners corners;
  final Rect2D roi;
  final int midHeight;
  final int imageWidth;
  final int imageHeight;
  final String? videoHash;

  Map<String, dynamic> toJson() => {
        'corners': corners.toIntPairs(),
        'roi_corners': roi.toCornerPairs(),
        'mid_height': midHeight,
        'image_width': imageWidth,
        'image_height': imageHeight,
        'video_hash': videoHash,
      };

  factory CourtAnnotation.fromJson(Map<String, dynamic> json) => CourtAnnotation(
        corners: CourtCorners.fromJsonList(json['corners'] as List<dynamic>),
        roi: Rect2D.fromCornerPairs(json['roi_corners'] as List<dynamic>),
        midHeight: (json['mid_height'] as num).toInt(),
        imageWidth: (json['image_width'] as num).toInt(),
        imageHeight: (json['image_height'] as num).toInt(),
        videoHash: json['video_hash'] as String?,
      );
}
