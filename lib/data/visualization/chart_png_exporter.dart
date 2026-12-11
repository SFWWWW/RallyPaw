import '../../platform/io.dart';
import 'dart:math' as math;

import 'package:image/image.dart' as img;

import '../../core/constants/court_constants.dart';
import '../../domain/models/point2d.dart';
import 'kde_heatmap_engine.dart';

/// 高清位置热力图 & 散点图离线 PNG 导出器（300 DPI 等效高分辨率，深色主题 + 标准羽毛球场线条）。
class ChartPngExporter {
  ChartPngExporter._();

  static Future<File> exportHeatmapPng({
    required String outputPath,
    required List<Point2D> upperCourtPoints,
    required List<Point2D> lowerCourtPoints,
    int width = 1200,
    int height = 2200,
  }) async {
    final canvas = _createCourtCanvas(width, height);
    final padX = (width * 0.10).round();
    final padY = (height * 0.06).round();
    final courtW = width - 2 * padX;
    final courtH = height - 2 * padY;

    final upperGrid = KdeHeatmapEngine.computeGrid(upperCourtPoints);
    final lowerGrid = KdeHeatmapEngine.computeGrid(lowerCourtPoints);

    // 混合热力图层（上场亮红 #ff6363，下场亮蓝 #63c6ff，12 级等高线阶梯）
    for (var py = 0; py < courtH; py++) {
      final fy = py / courtH * (upperGrid.gridY - 1);
      final gy = fy.floor().clamp(0, upperGrid.gridY - 1);
      for (var px = 0; px < courtW; px++) {
        final fx = px / courtW * (upperGrid.gridX - 1);
        final gx = fx.floor().clamp(0, upperGrid.gridX - 1);

        final u = upperGrid.at(gx, gy);
        final l = lowerGrid.at(gx, gy);
        if (u < 0.04 && l < 0.04) continue;

        final uLevel = (u * 12).floor() / 12.0;
        final lLevel = (l * 12).floor() / 12.0;

        final base = canvas.getPixel(padX + px, padY + py);
        var r = base.r.toDouble();
        var g = base.g.toDouble();
        var b = base.b.toDouble();

        if (uLevel >= 0.04) {
          final a = (uLevel * 0.88).clamp(0.0, 0.92);
          r = r * (1 - a) + 255 * a;
          g = g * (1 - a) + 99 * a;
          b = b * (1 - a) + 99 * a;
        }
        if (lLevel >= 0.04) {
          final a = (lLevel * 0.88).clamp(0.0, 0.92);
          r = r * (1 - a) + 99 * a;
          g = g * (1 - a) + 198 * a;
          b = b * (1 - a) + 255 * a;
        }

        canvas.setPixelRgb(
          padX + px,
          padY + py,
          r.round().clamp(0, 255),
          g.round().clamp(0, 255),
          b.round().clamp(0, 255),
        );
      }
    }

    // 顶层重绘清晰标准球场线
    _drawStandardCourtLines(canvas, padX, padY, courtW, courtH);

    final file = File(outputPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(img.encodePng(canvas), flush: true);
    return file;
  }

  static Future<File> exportScatterPng({
    required String outputPath,
    required List<Point2D> upperCourtPoints,
    required List<Point2D> lowerCourtPoints,
    int width = 1200,
    int height = 2200,
  }) async {
    final canvas = _createCourtCanvas(width, height);
    final padX = (width * 0.10).round();
    final padY = (height * 0.06).round();
    final courtW = width - 2 * padX;
    final courtH = height - 2 * padY;

    _drawStandardCourtLines(canvas, padX, padY, courtW, courtH);

    final upperColor = img.ColorRgba8(255, 99, 99, 210);
    final lowerColor = img.ColorRgba8(99, 198, 255, 210);

    // 上半场球员：圆形标记 (o)
    for (final pt in upperCourtPoints) {
      if (pt.x < 0 ||
          pt.x > CourtConstants.courtWidth ||
          pt.y < 0 ||
          pt.y > CourtConstants.courtLength) {
        continue;
      }
      final cx = padX + (pt.x / CourtConstants.courtWidth * courtW).round();
      final cy = padY + (pt.y / CourtConstants.courtLength * courtH).round();
      img.fillCircle(canvas, x: cx, y: cy, radius: 7, color: upperColor);
    }

    // 下半场球员：三角形标记 (^)
    for (final pt in lowerCourtPoints) {
      if (pt.x < 0 ||
          pt.x > CourtConstants.courtWidth ||
          pt.y < 0 ||
          pt.y > CourtConstants.courtLength) {
        continue;
      }
      final cx = padX + (pt.x / CourtConstants.courtWidth * courtW).round();
      final cy = padY + (pt.y / CourtConstants.courtLength * courtH).round();
      _drawTriangle(canvas, cx, cy, 8, lowerColor);
    }

    final file = File(outputPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(img.encodePng(canvas), flush: true);
    return file;
  }

  static img.Image _createCourtCanvas(int width, int height) {
    final canvas = img.Image(width: width, height: height);
    img.fill(canvas, color: img.ColorRgb8(26, 26, 26));
    return canvas;
  }

  static void _drawStandardCourtLines(
    img.Image canvas,
    int padX,
    int padY,
    int courtW,
    int courtH,
  ) {
    final lineColor = img.ColorRgb8(187, 187, 187);
    int mx(double m) => padX + (m / CourtConstants.courtWidth * courtW).round();
    int my(double m) =>
        padY + (m / CourtConstants.courtLength * courtH).round();

    void drawThickLine(int x1, int y1, int x2, int y2) {
      img.drawLine(
        canvas,
        x1: x1,
        y1: y1,
        x2: x2,
        y2: y2,
        color: lineColor,
        thickness: 4,
      );
    }

    const w = CourtConstants.courtWidth;
    const l = CourtConstants.courtLength;
    const sm = CourtConstants.singlesMargin;
    const bs = CourtConstants.backServiceOffset;
    const sTop = CourtConstants.netY - CourtConstants.serviceLineFromNet;
    const sBot = CourtConstants.netY + CourtConstants.serviceLineFromNet;

    // 外框
    drawThickLine(mx(0), my(0), mx(w), my(0));
    drawThickLine(mx(w), my(0), mx(w), my(l));
    drawThickLine(mx(w), my(l), mx(0), my(l));
    drawThickLine(mx(0), my(l), mx(0), my(0));

    // 单打线
    drawThickLine(mx(sm), my(0), mx(sm), my(l));
    drawThickLine(mx(w - sm), my(0), mx(w - sm), my(l));

    // 前后发球线
    drawThickLine(mx(0), my(bs), mx(w), my(bs));
    drawThickLine(mx(0), my(l - bs), mx(w), my(l - bs));
    drawThickLine(mx(0), my(sTop), mx(w), my(sTop));
    drawThickLine(mx(0), my(sBot), mx(w), my(sBot));

    // 中线
    drawThickLine(mx(w / 2), my(0), mx(w / 2), my(sTop));
    drawThickLine(mx(w / 2), my(sBot), mx(w / 2), my(l));

    // 球网虚线
    final netY = my(CourtConstants.netY);
    for (var x = mx(0); x < mx(w); x += 28) {
      drawThickLine(x, netY, math.min(x + 14, mx(w)), netY);
    }
  }

  static void _drawTriangle(
    img.Image canvas,
    int cx,
    int cy,
    int size,
    img.Color color,
  ) {
    final top = img.Point(cx, cy - size);
    final left = img.Point(cx - size, cy + size);
    final right = img.Point(cx + size, cy + size);
    img.fillPolygon(canvas, vertices: [top, right, left], color: color);
  }
}
