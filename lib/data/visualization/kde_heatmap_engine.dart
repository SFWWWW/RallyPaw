import 'dart:math' as math;
import 'dart:typed_data';

import '../../core/constants/court_constants.dart';
import '../../domain/models/point2d.dart';

/// 2D 核密度估计 (KDE) 热力图网格数据（与 Python seaborn kdeplot 球场坐标系一致）。
class KdeGrid {
  const KdeGrid({
    required this.gridX,
    required this.gridY,
    required this.values,
    required this.maxDensity,
  });

  final int gridX;
  final int gridY;

  /// 长度为 gridX * gridY，归一化到 [0.0, 1.0]
  final Float32List values;
  final double maxDensity;

  double at(int gx, int gy) => values[gy * gridX + gx];
}

/// 移动端高效二维高斯核密度估计器（支持 Scott/Silverman 自适应带宽）。
class KdeHeatmapEngine {
  KdeHeatmapEngine._();

  static KdeGrid computeGrid(
    List<Point2D> courtPoints, {
    int gridX = 45,
    int gridY = 90,
    double courtWidth = CourtConstants.courtWidth,
    double courtLength = CourtConstants.courtLength,
    double bandwidthScale = 1.0,
  }) {
    final values = Float32List(gridX * gridY);
    final valid = courtPoints
        .where((p) =>
            p.x >= 0 && p.x <= courtWidth && p.y >= 0 && p.y <= courtLength)
        .toList(growable: false);
    if (valid.isEmpty) {
      return KdeGrid(gridX: gridX, gridY: gridY, values: values, maxDensity: 0);
    }

    // Silverman 规则自适应带宽
    final n = valid.length.toDouble();
    final factor = math.pow(n, -1.0 / 6.0) * bandwidthScale;
    final stdX = _stdDev(valid.map((p) => p.x));
    final stdY = _stdDev(valid.map((p) => p.y));
    final bwX = math.max(0.28, (stdX > 1e-3 ? stdX : 0.7) * factor);
    final bwY = math.max(0.38, (stdY > 1e-3 ? stdY : 1.0) * factor);
    final inv2Bx2 = 1.0 / (2.0 * bwX * bwX);
    final inv2By2 = 1.0 / (2.0 * bwY * bwY);

    var maxVal = 0.0;
    for (var gy = 0; gy < gridY; gy++) {
      final cy = (gy + 0.5) / gridY * courtLength;
      final row = gy * gridX;
      for (var gx = 0; gx < gridX; gx++) {
        final cx = (gx + 0.5) / gridX * courtWidth;
        var sum = 0.0;
        for (final pt in valid) {
          final dx = cx - pt.x;
          final dy = cy - pt.y;
          final exponent = -(dx * dx * inv2Bx2 + dy * dy * inv2By2);
          if (exponent > -10.0) {
            sum += math.exp(exponent);
          }
        }
        values[row + gx] = sum;
        if (sum > maxVal) maxVal = sum;
      }
    }

    if (maxVal > 0) {
      for (var i = 0; i < values.length; i++) {
        values[i] = (values[i] / maxVal).clamp(0.0, 1.0);
      }
    }

    return KdeGrid(
      gridX: gridX,
      gridY: gridY,
      values: values,
      maxDensity: maxVal,
    );
  }

  static double _stdDev(Iterable<double> vals) {
    final list = vals.toList(growable: false);
    if (list.length < 2) return 0.0;
    final mean = list.reduce((a, b) => a + b) / list.length;
    var varSum = 0.0;
    for (final v in list) {
      final d = v - mean;
      varSum += d * d;
    }
    return math.sqrt(varSum / (list.length - 1));
  }
}
