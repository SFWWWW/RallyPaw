import 'dart:math' as math;

/// 二维点坐标（可用于图像像素空间或标准球场物理米坐标系）。
class Point2D {
  const Point2D(this.x, this.y);

  final double x;
  final double y;

  double distanceTo(Point2D other) {
    final dx = x - other.x;
    final dy = y - other.y;
    return math.sqrt(dx * dx + dy * dy);
  }

  Point2D operator +(Point2D other) => Point2D(x + other.x, y + other.y);
  Point2D operator -(Point2D other) => Point2D(x - other.x, y - other.y);
  Point2D scale(double sx, [double? sy]) => Point2D(x * sx, y * (sy ?? sx));

  List<double> toList({int? fractionDigits}) {
    if (fractionDigits == null) return [x, y];
    final factor = math.pow(10, fractionDigits).toDouble();
    return [
      (x * factor).round() / factor,
      (y * factor).round() / factor,
    ];
  }

  factory Point2D.fromList(List<dynamic> list) {
    return Point2D(
      (list[0] as num).toDouble(),
      (list[1] as num).toDouble(),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Point2D && x == other.x && y == other.y;

  @override
  int get hashCode => Object.hash(x, y);

  @override
  String toString() => 'Point2D(${x.toStringAsFixed(2)}, ${y.toStringAsFixed(2)})';
}

/// 轴对齐矩形区域（图像坐标像素）。
class Rect2D {
  const Rect2D({
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
  });

  final double x1;
  final double y1;
  final double x2;
  final double y2;

  double get width => (x2 - x1).abs();
  double get height => (y2 - y1).abs();
  Point2D get topLeft => Point2D(x1, y1);
  Point2D get bottomRight => Point2D(x2, y2);

  bool contains(Point2D p, {double padding = 0}) {
    return p.x >= x1 - padding &&
        p.x <= x2 + padding &&
        p.y >= y1 - padding &&
        p.y <= y2 + padding;
  }

  List<List<int>> toCornerPairs() => [
        [x1.round(), y1.round()],
        [x2.round(), y2.round()],
      ];

  factory Rect2D.fromCornerPairs(List<dynamic> pairs) {
    final p1 = pairs[0] as List<dynamic>;
    final p2 = pairs[1] as List<dynamic>;
    return Rect2D(
      x1: (p1[0] as num).toDouble(),
      y1: (p1[1] as num).toDouble(),
      x2: (p2[0] as num).toDouble(),
      y2: (p2[1] as num).toDouble(),
    );
  }
}
