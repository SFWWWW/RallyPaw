import '../../platform/io.dart';
import 'dart:math' as math;

import 'package:image/image.dart' as img;

import '../../core/constants/court_constants.dart';
import '../../domain/models/point2d.dart';
import '../../domain/models/shot_analytics.dart';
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

  /// v1.02 导出高清「羽毛球落点轨迹统计图」PNG。
  static Future<File> exportShuttleLandingPng({
    required String outputPath,
    required ShotAnalyticsSummary analytics,
    int width = 1200,
    int height = 2200,
  }) async {
    final canvas = _createCourtCanvas(width, height);
    const outMarginM = 0.85;
    final padX = (width * 0.08).round();
    final padY = (height * 0.05).round();
    final plotW = width - 2 * padX;
    final plotH = height - 2 * padY;
    final totalW = CourtConstants.courtWidth + outMarginM * 2;
    final totalL = CourtConstants.courtLength + outMarginM * 2;

    int mx(double m) => padX + (((m + outMarginM) / totalW) * plotW).round();
    int my(double m) => padY + (((m + outMarginM) / totalL) * plotH).round();

    final cLeft = mx(0);
    final cTop = my(0);
    final cW = mx(CourtConstants.courtWidth) - cLeft;
    final cH = my(CourtConstants.courtLength) - cTop;

    // 淡绿色界内底色
    img.fillRect(
      canvas,
      x1: cLeft,
      y1: cTop,
      x2: cLeft + cW,
      y2: cTop + cH,
      color: img.ColorRgb8(18, 44, 34),
    );
    _drawStandardCourtLines(canvas, cLeft, cTop, cW, cH);

    // 绘制飞行轨迹
    for (final seg in analytics.trajectories) {
      if (seg.courtPoints.length < 2) continue;
      final color = switch (seg.hitter) {
        PlayerSide.upper => img.ColorRgba8(255, 138, 101, 210),
        PlayerSide.lower => img.ColorRgba8(79, 195, 247, 210),
        null => img.ColorRgba8(255, 213, 79, 200),
      };
      for (var i = 0; i < seg.courtPoints.length - 1; i++) {
        final a = seg.courtPoints[i];
        final b = seg.courtPoints[i + 1];
        img.drawLine(
          canvas,
          x1: mx(a.x),
          y1: my(a.y),
          x2: mx(b.x),
          y2: my(b.y),
          color: color,
          thickness: seg.isTerminal ? 5 : 3,
        );
      }
    }

    // 绘制落点（界内绿点 / 界外红叉 / 中途接击琥珀菱形）
    final inColor = img.ColorRgba8(0, 230, 118, 245);
    final outColor = img.ColorRgba8(255, 82, 82, 245);
    final midColor = img.ColorRgba8(255, 193, 7, 230);
    final white = img.ColorRgb8(255, 255, 255);

    for (final lp in analytics.landingPoints) {
      final cx = mx(lp.courtPosition.x);
      final cy = my(lp.courtPosition.y);
      if (lp.isTerminalLanding) {
        if (lp.inDoublesCourt) {
          img.fillCircle(canvas, x: cx, y: cy, radius: 13, color: white);
          img.fillCircle(canvas, x: cx, y: cy, radius: 10, color: inColor);
        } else {
          img.drawLine(
            canvas,
            x1: cx - 12,
            y1: cy - 12,
            x2: cx + 12,
            y2: cy + 12,
            color: outColor,
            thickness: 5,
          );
          img.drawLine(
            canvas,
            x1: cx + 12,
            y1: cy - 12,
            x2: cx - 12,
            y2: cy + 12,
            color: outColor,
            thickness: 5,
          );
        }
      } else {
        _drawDiamond(canvas, cx, cy, 10, midColor);
      }
    }

    final file = File(outputPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(img.encodePng(canvas), flush: true);
    return file;
  }

  /// v1.02 导出高清「击球点分布统计图」PNG。
  static Future<File> exportHitPointsPng({
    required String outputPath,
    required ShotAnalyticsSummary analytics,
    int width = 1200,
    int height = 2200,
  }) async {
    final canvas = _createCourtCanvas(width, height);
    final padX = (width * 0.10).round();
    final padY = (height * 0.06).round();
    final courtW = width - 2 * padX;
    final courtH = height - 2 * padY;

    final upperHits = analytics.hitEvents
        .where((e) => e.hitter == PlayerSide.upper)
        .map((e) => e.hitCourtPosition)
        .toList(growable: false);
    final lowerHits = analytics.hitEvents
        .where((e) => e.hitter == PlayerSide.lower)
        .map((e) => e.hitCourtPosition)
        .toList(growable: false);

    // 叠加柔和密度底纹
    final uGrid = KdeHeatmapEngine.computeGrid(upperHits);
    final lGrid = KdeHeatmapEngine.computeGrid(lowerHits);
    for (var py = 0; py < courtH; py++) {
      final gy = (py / courtH * (uGrid.gridY - 1)).floor().clamp(0, uGrid.gridY - 1);
      for (var px = 0; px < courtW; px++) {
        final gx = (px / courtW * (uGrid.gridX - 1)).floor().clamp(0, uGrid.gridX - 1);
        final u = uGrid.at(gx, gy);
        final l = lGrid.at(gx, gy);
        if (u < 0.08 && l < 0.08) continue;
        final base = canvas.getPixel(padX + px, padY + py);
        var r = base.r.toDouble();
        var g = base.g.toDouble();
        var b = base.b.toDouble();
        if (u >= 0.08) {
          final a = (u * 0.45).clamp(0.0, 0.5);
          r = r * (1 - a) + 255 * a;
          g = g * (1 - a) + 99 * a;
          b = b * (1 - a) + 99 * a;
        }
        if (l >= 0.08) {
          final a = (l * 0.45).clamp(0.0, 0.5);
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

    _drawStandardCourtLines(canvas, padX, padY, courtW, courtH);

    final upperColor = img.ColorRgba8(255, 99, 99, 235);
    final lowerColor = img.ColorRgba8(99, 198, 255, 235);
    final white = img.ColorRgb8(255, 255, 255);

    for (final hit in analytics.hitEvents) {
      final pt = hit.hitCourtPosition;
      final cx = (padX + (pt.x / CourtConstants.courtWidth * courtW).round())
          .clamp(16, width - 16);
      final cy = (padY + (pt.y / CourtConstants.courtLength * courtH).round())
          .clamp(16, height - 16);
      final r = (10 + (hit.outboundSpeedPxPerSec / 350.0).clamp(0.0, 8.0)).round();
      if (hit.hitter == PlayerSide.upper) {
        img.fillCircle(canvas, x: cx, y: cy, radius: r + 2, color: white);
        img.fillCircle(canvas, x: cx, y: cy, radius: r, color: upperColor);
      } else {
        _drawTriangle(canvas, cx, cy, r + 2, white);
        _drawTriangle(canvas, cx, cy, r, lowerColor);
      }
    }

    final file = File(outputPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(img.encodePng(canvas), flush: true);
    return file;
  }

  /// v1.02 导出高清「击球瞬间球员位置统计图」PNG。
  static Future<File> exportPlayerHitPositionsPng({
    required String outputPath,
    required ShotAnalyticsSummary analytics,
    int width = 1200,
    int height = 2200,
  }) async {
    final canvas = _createCourtCanvas(width, height);
    final padX = (width * 0.10).round();
    final padY = (height * 0.06).round();
    final courtW = width - 2 * padX;
    final courtH = height - 2 * padY;

    _drawStandardCourtLines(canvas, padX, padY, courtW, courtH);

    final upperColor = img.ColorRgba8(255, 99, 99, 235);
    final lowerColor = img.ColorRgba8(99, 198, 255, 235);
    final white = img.ColorRgb8(255, 255, 255);

    for (final hit in analytics.hitEvents) {
      final u = hit.upperPlayerCourt;
      if (u != null) {
        final cx = (padX + (u.x / CourtConstants.courtWidth * courtW).round())
            .clamp(16, width - 16);
        final cy = (padY + (u.y / CourtConstants.courtLength * courtH).round())
            .clamp(16, height - 16);
        if (hit.hitter == PlayerSide.upper) {
          img.fillCircle(canvas, x: cx, y: cy, radius: 13, color: white);
          img.fillCircle(canvas, x: cx, y: cy, radius: 10, color: upperColor);
        } else {
          img.drawCircle(canvas, x: cx, y: cy, radius: 11, color: upperColor);
          img.drawCircle(canvas, x: cx, y: cy, radius: 10, color: upperColor);
        }
      }

      final l = hit.lowerPlayerCourt;
      if (l != null) {
        final cx = (padX + (l.x / CourtConstants.courtWidth * courtW).round())
            .clamp(16, width - 16);
        final cy = (padY + (l.y / CourtConstants.courtLength * courtH).round())
            .clamp(16, height - 16);
        if (hit.hitter == PlayerSide.lower) {
          _drawTriangle(canvas, cx, cy, 13, white);
          _drawTriangle(canvas, cx, cy, 10, lowerColor);
        } else {
          _drawTriangleOutline(canvas, cx, cy, 12, lowerColor);
        }
      }
    }

    final file = File(outputPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(img.encodePng(canvas), flush: true);
    return file;
  }

  /// v1.03 导出高清「双半场九宫格落点占比统计图」PNG。
  static Future<File> exportLandingZonesPng({
    required String outputPath,
    required ShotAnalyticsSummary analytics,
    int width = 1200,
    int height = 2200,
  }) async {
    final canvas = _createCourtCanvas(width, height);
    final padX = (width * 0.10).round();
    final padY = (height * 0.06).round();
    final courtW = width - 2 * padX;
    final courtH = height - 2 * padY;

    int mx(double m) => padX + (m / CourtConstants.courtWidth * courtW).round();
    int my(double m) =>
        padY + (m / CourtConstants.courtLength * courtH).round();

    const w = CourtConstants.courtWidth;
    const netY = CourtConstants.netY;
    const colBounds = [0.0, w / 3.0, w * 2.0 / 3.0, w];
    const depthBounds = [0.0, 2.20, 4.60, 6.70];

    void paintHalf(LandingZoneStats stats, bool isUpperHalf, int rBase, int gBase, int bBase) {
      for (var row = 0; row < 3; row++) {
        final d1 = depthBounds[row];
        final d2 = depthBounds[row + 1];
        final yA = isUpperHalf ? netY - d2 : netY + d1;
        final yB = isUpperHalf ? netY - d1 : netY + d2;
        for (var col = 0; col < 3; col++) {
          final x1 = mx(colBounds[col]);
          final y1 = my(yA);
          final x2 = mx(colBounds[col + 1]);
          final y2 = my(yB);
          final ratio = stats.ratioAt(row, col);
          final a = ratio > 0 ? (0.16 + ratio * 0.68).clamp(0.16, 0.82) : 0.05;
          final r = (26 * (1 - a) + rBase * a).round().clamp(0, 255);
          final g = (26 * (1 - a) + gBase * a).round().clamp(0, 255);
          final b = (26 * (1 - a) + bBase * a).round().clamp(0, 255);
          img.fillRect(
            canvas,
            x1: x1,
            y1: y1,
            x2: x2,
            y2: y2,
            color: img.ColorRgb8(r, g, b),
          );
          img.drawRect(
            canvas,
            x1: x1,
            y1: y1,
            x2: x2,
            y2: y2,
            color: img.ColorRgb8(90, 90, 90),
            thickness: 2,
          );
          final count = stats.countAt(row, col);
          if (count > 0) {
            final label = '${(ratio * 100).round()}% ($count)';
            final cx = ((x1 + x2) / 2).round() - (label.length * 7);
            final cy = ((y1 + y2) / 2).round() - 10;
            img.drawString(
              canvas,
              label,
              font: img.arial24,
              x: cx.clamp(x1 + 8, x2 - 8),
              y: cy.clamp(y1 + 8, y2 - 8),
              color: img.ColorRgb8(255, 255, 255),
            );
          }
        }
      }
    }

    paintHalf(analytics.upperHalfLandingZones, true, 99, 198, 255);
    paintHalf(analytics.lowerHalfLandingZones, false, 255, 99, 99);
    _drawStandardCourtLines(canvas, padX, padY, courtW, courtH);

    final file = File(outputPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(img.encodePng(canvas), flush: true);
    return file;
  }

  /// v1.04 导出高清「逐拍出球初速走势图」PNG。
  static Future<File> exportShuttleSpeedPng({
    required String outputPath,
    required ShotAnalyticsSummary analytics,
    int width = 1600,
    int height = 1000,
  }) async {
    final canvas = _createCourtCanvas(width, height);
    final shots = analytics.trajectories
        .where((t) =>
            t.estimatedLaunchSpeedKmh != null &&
            t.estimatedLaunchSpeedKmh! > 0)
        .toList(growable: false);

    final padL = (width * 0.09).round();
    final padR = (width * 0.05).round();
    final padT = (height * 0.14).round();
    final padB = (height * 0.10).round();
    final plotW = width - padL - padR;
    final plotH = height - padT - padB;

    final headerText =
        'RALLYPAW SHOT LAUNCH SPEED (KM/H)   UPPER PEAK: ${analytics.upperMetrics.peakLaunchSpeedKmh.round()}   LOWER PEAK: ${analytics.lowerMetrics.peakLaunchSpeedKmh.round()}';
    img.drawString(
      canvas,
      headerText,
      font: img.arial24,
      x: padL,
      y: (padT * 0.35).round(),
      color: img.ColorRgb8(235, 240, 245),
    );

    var peakVal = 150.0;
    var peakIdx = -1;
    for (var i = 0; i < shots.length; i++) {
      final v = shots[i].estimatedLaunchSpeedKmh ?? 0.0;
      if (v > peakVal) {
        peakVal = v;
        peakIdx = i;
      }
    }
    final maxScale = ((peakVal / 50.0).ceil() * 50.0).clamp(200.0, 400.0);

    // 坐标网格线（0 / 100 / 200 / 300 km/h）
    final gridColor = img.ColorRgb8(62, 68, 76);
    for (var tick = 0; tick <= maxScale.round(); tick += 100) {
      final y = padT + (plotH * (1.0 - tick / maxScale)).round();
      img.drawLine(
        canvas,
        x1: padL,
        y1: y,
        x2: padL + plotW,
        y2: y,
        color: gridColor,
        thickness: 2,
      );
      img.drawString(
        canvas,
        '$tick',
        font: img.arial24,
        x: math.max(12, padL - 68),
        y: y - 12,
        color: img.ColorRgb8(170, 178, 188),
      );
    }

    if (shots.isNotEmpty) {
      final ptsX = <int>[];
      final ptsY = <int>[];
      for (var i = 0; i < shots.length; i++) {
        final fracX = shots.length == 1 ? 0.5 : i / (shots.length - 1);
        final cx = padL + (fracX * plotW).round();
        final v =
            (shots[i].estimatedLaunchSpeedKmh ?? 0.0).clamp(0.0, maxScale);
        final cy = padT + (plotH * (1.0 - v / maxScale)).round();
        ptsX.add(cx);
        ptsY.add(cy);
      }

      // 折线连接
      for (var i = 0; i < ptsX.length - 1; i++) {
        img.drawLine(
          canvas,
          x1: ptsX[i],
          y1: ptsY[i],
          x2: ptsX[i + 1],
          y2: ptsY[i + 1],
          color: img.ColorRgb8(140, 150, 165),
          thickness: 3,
        );
      }

      final upperColor = img.ColorRgb8(255, 99, 99);
      final lowerColor = img.ColorRgb8(99, 198, 255);
      final peakRing = img.ColorRgb8(255, 213, 79);

      for (var i = 0; i < shots.length; i++) {
        final col =
            shots[i].hitter == PlayerSide.upper ? upperColor : lowerColor;
        final isPeak = i == peakIdx;
        if (isPeak) {
          img.fillCircle(
            canvas,
            x: ptsX[i],
            y: ptsY[i],
            radius: 14,
            color: peakRing,
          );
          final label = '${(shots[i].estimatedLaunchSpeedKmh ?? 0).round()} km/h';
          img.drawString(
            canvas,
            label,
            font: img.arial24,
            x: (ptsX[i] - 42).clamp(padL, width - padR - 120),
            y: math.max(padT, ptsY[i] - 42),
            color: peakRing,
          );
        }
        img.fillCircle(
          canvas,
          x: ptsX[i],
          y: ptsY[i],
          radius: isPeak ? 10 : 8,
          color: col,
        );
      }
    }

    final file = File(outputPath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(img.encodePng(canvas), flush: true);
    return file;
  }

  /// v1.05 导出 300 DPI 级别 3D 侧视飞行高度剖面 PNG（0–13.4m × 0–7m + 1.524m 球网立柱）。
  static Future<File> exportSideElevation3DPng({
    required String outputPath,
    required ShotAnalyticsSummary analytics,
    int width = 1400,
    int height = 760,
  }) async {
    final canvas = _createCourtCanvas(width, height);
    const padL = 100;
    const padR = 50;
    const padT = 84;
    const padB = 90;
    final plotW = width - padL - padR;
    final plotH = height - padT - padB;

    const maxY = CourtConstants.courtLength; // 13.4m
    const maxZ = 7.0;

    int pxX(double courtY) =>
        padL + ((courtY.clamp(0.0, maxY) / maxY) * plotW).round();
    int pxZ(double heightZ) =>
        padT + ((1.0 - (heightZ.clamp(0.0, maxZ) / maxZ)) * plotH).round();

    img.drawString(
      canvas,
      'RallyPaw 3D Shuttle Flight Elevation Profile (Side View)',
      font: img.arial24,
      x: padL,
      y: 26,
      color: img.ColorRgb8(240, 244, 248),
    );

    // 高度刻度网格线
    final gridColor = img.ColorRgb8(46, 54, 62);
    for (var hz = 0; hz <= 7; hz++) {
      final py = pxZ(hz.toDouble());
      img.drawLine(
        canvas,
        x1: padL,
        y1: py,
        x2: padL + plotW,
        y2: py,
        color: hz == 0 ? img.ColorRgb8(150, 160, 170) : gridColor,
        thickness: hz == 0 ? 3 : 2,
      );
      img.drawString(
        canvas,
        '${hz}m',
        font: img.arial24,
        x: math.max(16, padL - 62),
        y: py - 12,
        color: img.ColorRgb8(168, 178, 190),
      );
    }

    // 关键纵向标记：底线 / 发球线 / 球网
    final netPxX = pxX(CourtConstants.netY);
    final netTopPxY = pxZ(CourtConstants.netHeight);
    img.drawLine(
      canvas,
      x1: netPxX,
      y1: pxZ(0.0),
      x2: netPxX,
      y2: netTopPxY,
      color: img.ColorRgb8(0, 230, 118),
      thickness: 6,
    );
    img.drawString(
      canvas,
      'NET 1.524m',
      font: img.arial14,
      x: netPxX - 38,
      y: netTopPxY - 22,
      color: img.ColorRgb8(0, 230, 118),
    );

    final upperColor = img.ColorRgb8(255, 99, 99);
    final lowerColor = img.ColorRgb8(99, 198, 255);
    for (final seg in analytics.trajectories) {
      final t3d = seg.trajectory3D;
      if (t3d == null || t3d.points3D.length < 2) continue;
      final col = seg.hitter == PlayerSide.upper ? upperColor : lowerColor;
      final pts = t3d.points3D;
      for (var i = 0; i < pts.length - 1; i++) {
        img.drawLine(
          canvas,
          x1: pxX(pts[i].y),
          y1: pxZ(pts[i].z),
          x2: pxX(pts[i + 1].y),
          y2: pxZ(pts[i + 1].z),
          color: col,
          thickness: 3,
        );
      }
      img.fillCircle(
        canvas,
        x: pxX(pts.first.y),
        y: pxZ(pts.first.z),
        radius: 6,
        color: col,
      );
    }

    img.drawString(
      canvas,
      'Upper Half (0m)                         Net (6.7m)                         Lower Half (13.4m)',
      font: img.arial24,
      x: padL,
      y: height - 52,
      color: img.ColorRgb8(170, 180, 190),
    );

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

  static void _drawTriangleOutline(
    img.Image canvas,
    int cx,
    int cy,
    int size,
    img.Color color,
  ) {
    final tx = cx;
    final ty = cy - size;
    final lx = cx - size;
    final ly = cy + size;
    final rx = cx + size;
    final ry = cy + size;
    img.drawLine(canvas, x1: tx, y1: ty, x2: rx, y2: ry, color: color, thickness: 3);
    img.drawLine(canvas, x1: rx, y1: ry, x2: lx, y2: ly, color: color, thickness: 3);
    img.drawLine(canvas, x1: lx, y1: ly, x2: tx, y2: ty, color: color, thickness: 3);
  }

  static void _drawDiamond(
    img.Image canvas,
    int cx,
    int cy,
    int size,
    img.Color color,
  ) {
    final pts = [
      img.Point(cx, cy - size),
      img.Point(cx + size, cy),
      img.Point(cx, cy + size),
      img.Point(cx - size, cy),
    ];
    img.fillPolygon(canvas, vertices: pts, color: color);
  }
}
