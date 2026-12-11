import 'dart:math' as math;
import 'dart:typed_data';

import '../../core/constants/court_constants.dart';
import '../models/court_models.dart';
import '../models/point2d.dart';
import 'court_mapper.dart';

/// 距离场支撑数据，用于评估标准球场投影线与图像白/黄线掩码的吻合度。
class LineSupportField {
  const LineSupportField({
    required this.width,
    required this.height,
    required this.distanceMap,
    required this.tolerance,
  });

  final int width;
  final int height;
  final Float32List distanceMap;
  final double tolerance;

  double distanceAt(int x, int y) => distanceMap[y * width + x];
}

/// 标准羽毛球场参考几何模型（1:1 移植 badminton_analysis/court/reference.py）。
class BadmintonCourtReference {
  BadmintonCourtReference() {
    const w = CourtConstants.courtWidth;
    const l = CourtConstants.courtLength;
    const sm = CourtConstants.singlesMargin;
    const netY = l / 2.0;
    const sTop = netY - CourtConstants.serviceLineFromNet;
    const sBot = netY + CourtConstants.serviceLineFromNet;
    const bsTop = CourtConstants.backServiceOffset;
    const bsBot = l - CourtConstants.backServiceOffset;
    const cx = w / 2.0;

    courtCorners = const [
      Point2D(0, 0),
      Point2D(w, 0),
      Point2D(w, l),
      Point2D(0, l),
    ];

    lines = const [
      (Point2D(0, 0), Point2D(w, 0), 1.35),
      (Point2D(w, 0), Point2D(w, l), 1.35),
      (Point2D(w, l), Point2D(0, l), 1.35),
      (Point2D(0, l), Point2D(0, 0), 1.35),
      (Point2D(sm, 0), Point2D(sm, l), 0.95),
      (Point2D(w - sm, 0), Point2D(w - sm, l), 0.95),
      (Point2D(0, bsTop), Point2D(w, bsTop), 1.0),
      (Point2D(0, bsBot), Point2D(w, bsBot), 1.0),
      (Point2D(0, sTop), Point2D(w, sTop), 1.15),
      (Point2D(0, sBot), Point2D(w, sBot), 1.15),
      (Point2D(cx, 0), Point2D(cx, sTop), 0.8),
      (Point2D(cx, sBot), Point2D(cx, l), 0.8),
      (Point2D(0, netY), Point2D(w, netY), 0.35),
    ];
  }

  late final List<Point2D> courtCorners;
  late final List<(Point2D, Point2D, double)> lines;

  /// 使用两遍 Chamfer (3-4 / 1-sqrt2) 快速近似计算到白/黄线像素的 L2 距离变换。
  LineSupportField prepareLineSupport(
    Uint8List binaryLineMask,
    int width,
    int height,
  ) {
    final size = width * height;
    const inf = 1e6;
    final dist = Float32List(size);
    for (var i = 0; i < size; i++) {
      dist[i] = binaryLineMask[i] > 0 ? 0.0 : inf;
    }

    const diag = 1.41421356;
    // Forward pass
    for (var y = 0; y < height; y++) {
      final row = y * width;
      for (var x = 0; x < width; x++) {
        final idx = row + x;
        var d = dist[idx];
        if (d == 0.0) continue;
        if (x > 0) d = math.min(d, dist[idx - 1] + 1.0);
        if (y > 0) {
          d = math.min(d, dist[idx - width] + 1.0);
          if (x > 0) d = math.min(d, dist[idx - width - 1] + diag);
          if (x + 1 < width) d = math.min(d, dist[idx - width + 1] + diag);
        }
        dist[idx] = d;
      }
    }

    // Backward pass
    for (var y = height - 1; y >= 0; y--) {
      final row = y * width;
      for (var x = width - 1; x >= 0; x--) {
        final idx = row + x;
        var d = dist[idx];
        if (d == 0.0) continue;
        if (x + 1 < width) d = math.min(d, dist[idx + 1] + 1.0);
        if (y + 1 < height) {
          d = math.min(d, dist[idx + width] + 1.0);
          if (x > 0) d = math.min(d, dist[idx + width - 1] + diag);
          if (x + 1 < width) d = math.min(d, dist[idx + width + 1] + diag);
        }
        dist[idx] = d;
      }
    }

    final tolerance = math.max(5.0, math.min(width, height) * 0.013);
    return LineSupportField(
      width: width,
      height: height,
      distanceMap: dist,
      tolerance: tolerance,
    );
  }

  /// 对给定四角点投影的标准球场 13 条线进行距离场支撑评分。
  (double, Map<String, dynamic>) scoreLineSupport(
    CourtCorners imageCorners,
    LineSupportField? support,
  ) {
    if (support == null) {
      return (0.0, _emptyDetails(0.0));
    }

    final matrix =
        HomographyMatrix.fromPointPairs(courtCorners, imageCorners.asList);
    if (matrix == null) {
      return (0.0, _emptyDetails(support.tolerance));
    }

    var weightedScore = 0.0;
    var totalWeight = 0.0;
    final coverages = <double>[];
    var supportedLines = 0;

    for (final (start, end, weight) in lines) {
      final p1 = matrix.transform(start);
      final p2 = matrix.transform(end);
      final samples = _sampleLine(p1, p2, support.width, support.height);
      if (samples == null || samples.isEmpty) continue;

      var lineScoreSum = 0.0;
      var hitCount = 0;
      for (final (sx, sy) in samples) {
        final d = support.distanceAt(sx, sy);
        final s = 1.0 - (d / support.tolerance).clamp(0.0, 1.0);
        lineScoreSum += s;
        if (d <= support.tolerance) hitCount++;
      }

      final lineScore = lineScoreSum / samples.length;
      final coverage = hitCount / samples.length;
      weightedScore += weight * (0.68 * lineScore + 0.32 * coverage);
      totalWeight += weight;
      coverages.add(coverage);
      if (coverage >= 0.42) supportedLines++;
    }

    if (totalWeight <= 0) {
      return (0.0, _emptyDetails(support.tolerance));
    }

    final score = (weightedScore / totalWeight).clamp(0.0, 1.0);
    final avgCoverage = coverages.isEmpty
        ? 0.0
        : coverages.reduce((a, b) => a + b) / coverages.length;

    return (
      score,
      {
        'reference_score': double.parse(score.toStringAsFixed(4)),
        'reference_coverage': double.parse(avgCoverage.toStringAsFixed(4)),
        'reference_supported_lines': supportedLines,
        'reference_tolerance_px':
            double.parse(support.tolerance.toStringAsFixed(2)),
      }
    );
  }

  List<(int, int)>? _sampleLine(
    Point2D start,
    Point2D end,
    int width,
    int height,
  ) {
    final length = start.distanceTo(end);
    if (length < 1.0) return null;

    final sampleCount = math.max(18, (length / 5.0).floor());
    final valid = <(int, int)>[];
    for (var i = 0; i < sampleCount; i++) {
      final t = sampleCount == 1 ? 0.0 : i / (sampleCount - 1);
      final x = start.x + (end.x - start.x) * t;
      final y = start.y + (end.y - start.y) * t;
      if (x >= 0 && x < width && y >= 0 && y < height) {
        valid.add((
          x.round().clamp(0, width - 1),
          y.round().clamp(0, height - 1),
        ));
      }
    }

    if (valid.length / sampleCount < 0.35) return null;
    return valid;
  }

  Map<String, dynamic> _emptyDetails(double tolerance) => {
        'reference_score': 0.0,
        'reference_coverage': 0.0,
        'reference_supported_lines': 0,
        'reference_tolerance_px': double.parse(tolerance.toStringAsFixed(2)),
      };
}
