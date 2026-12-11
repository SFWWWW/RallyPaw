import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../interfaces/detectors.dart';
import '../models/court_models.dart';
import '../models/frame_data.dart';
import '../models/point2d.dart';
import 'court_mapper.dart';
import 'court_reference.dart';

class _LineSegment {
  const _LineSegment({
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
    required this.length,
    required this.midX,
    required this.midY,
    required this.angleDeg,
  });

  final double x1;
  final double y1;
  final double x2;
  final double y2;
  final double length;
  final double midX;
  final double midY;
  final double angleDeg;
}

/// 球场四角自动检测器（1:1 移植 badminton_analysis/court/detector.py）：
/// 1. 缩放至 1080×720（内部快速处理，最终坐标映射回原分辨率）
/// 2. HSV 绿地主连通域分割 + 白色/黄色球场线提取 + 梯度边缘融合
/// 3. 霍夫变换线段检测与水平/侧边线去重
/// 4. 13 维几何 + 水平分布 + 距离场参考线综合评分
/// 5. 远端底线提升（_promote_far_baseline）
class CourtAutoDetector implements CourtDetector {
  CourtAutoDetector({BadmintonCourtReference? courtReference})
      : _courtReference = courtReference ?? BadmintonCourtReference();

  final BadmintonCourtReference _courtReference;

  static const int _workWidth = 540;
  static const int _workHeight = 360;

  @override
  Future<CourtDetectionResult> detectCourt(FrameImage templateImage) async {
    return detectCourtSync(templateImage);
  }

  /// 同步执行球场边界自动检测（便于在 Isolate 或测试中直接调用）。
  CourtDetectionResult detectCourtSync(FrameImage templateImage) {
    final origW = templateImage.width;
    final origH = templateImage.height;

    final resized = _resizeToRgb(templateImage, _workWidth, _workHeight);
    final masks = _buildMasks(resized, _workWidth, _workHeight);
    final lineMask = masks.$1;
    final refMask = masks.$2;

    final (horizontals, sides) =
        _detectLineSegments(lineMask, _workWidth, _workHeight);
    final lineSupport =
        _courtReference.prepareLineSupport(refMask, _workWidth, _workHeight);

    if (horizontals.length < 2 || sides.length < 2) {
      return CourtDetectionResult(
        corners: null,
        roi: null,
        midHeight: null,
        score: null,
        details: {
          'horizontal_count': horizontals.length,
          'side_count': sides.length,
        },
        isAutoDetected: true,
      );
    }

    horizontals.sort((a, b) => a.midY.compareTo(b.midY));
    sides.sort((a, b) => a.midX.compareTo(b.midX));

    double? bestScore;
    CourtCorners? bestCorners;
    Map<String, dynamic> bestDetails = const {};
    (_LineSegment, _LineSegment, _LineSegment, _LineSegment)? bestLines;

    for (var ti = 0; ti < horizontals.length; ti++) {
      final topLine = horizontals[ti];
      for (var bi = ti + 1; bi < horizontals.length; bi++) {
        final bottomLine = horizontals[bi];
        if (bottomLine.midY - topLine.midY < _workHeight * 0.28) continue;

        for (var li = 0; li < sides.length; li++) {
          final leftLine = sides[li];
          for (var ri = li + 1; ri < sides.length; ri++) {
            final rightLine = sides[ri];
            if (rightLine.midX - leftLine.midX < _workWidth * 0.22) continue;

            final tl = _lineIntersection(topLine, leftLine);
            final tr = _lineIntersection(topLine, rightLine);
            final br = _lineIntersection(bottomLine, rightLine);
            final bl = _lineIntersection(bottomLine, leftLine);
            if (tl == null || tr == null || br == null || bl == null) continue;

            final corners = CourtCorners(
              topLeft: tl,
              topRight: tr,
              bottomRight: br,
              bottomLeft: bl,
            );
            final scored = _scoreCourtQuad(
              corners: corners,
              width: _workWidth,
              height: _workHeight,
              lines: (topLine, bottomLine, leftLine, rightLine),
              lineMask: lineMask,
              horizontalLines: horizontals,
              lineSupport: lineSupport,
            );
            if (scored == null) continue;

            final (score, details) = scored;
            if (bestScore == null || score > bestScore) {
              bestScore = score;
              bestCorners = corners;
              bestDetails = details;
              bestLines = (topLine, bottomLine, leftLine, rightLine);
            }
          }
        }
      }
    }

    if (bestCorners == null || bestLines == null) {
      return CourtDetectionResult(
        corners: null,
        roi: null,
        midHeight: null,
        score: null,
        details: {
          'horizontal_count': horizontals.length,
          'side_count': sides.length,
        },
        isAutoDetected: true,
      );
    }

    // 远端底线提升（_promote_far_baseline）
    final promoted = _promoteFarBaseline(bestLines, horizontals, _workHeight);
    final tl = _lineIntersection(promoted.$1, promoted.$3);
    final tr = _lineIntersection(promoted.$1, promoted.$4);
    final br = _lineIntersection(promoted.$2, promoted.$4);
    final bl = _lineIntersection(promoted.$2, promoted.$3);

    var finalCorners = bestCorners;
    var finalScore = bestScore!;
    var finalDetails = bestDetails;
    if (tl != null && tr != null && br != null && bl != null) {
      final candidate = CourtCorners(
        topLeft: tl,
        topRight: tr,
        bottomRight: br,
        bottomLeft: bl,
      );
      final rescored = _scoreCourtQuad(
        corners: candidate,
        width: _workWidth,
        height: _workHeight,
        lines: promoted,
        lineMask: lineMask,
        horizontalLines: horizontals,
        lineSupport: lineSupport,
      );
      if (rescored != null) {
        finalCorners = candidate;
        finalScore = rescored.$1;
        finalDetails = rescored.$2;
      }
    }

    // 映射回原始图像分辨率
    final sx = origW / _workWidth;
    final sy = origH / _workHeight;
    final scaledCorners = finalCorners.scale(sx, sy);
    final roi = CourtMapper.computeExpandedRoi(scaledCorners, origW, origH);
    final mapper = CourtMapper(scaledCorners);

    return CourtDetectionResult(
      corners: scaledCorners,
      roi: roi,
      midHeight: mapper.midHeight,
      score: double.parse(finalScore.toStringAsFixed(2)),
      details: finalDetails,
      isAutoDetected: true,
    );
  }

  /// 构建绿地 ROI、融合线掩码与参考白/黄线掩码。
  (Uint8List, Uint8List) _buildMasks(Uint8List rgb, int width, int height) {
    final size = width * height;
    final green = Uint8List(size);
    final white = Uint8List(size);
    final yellow = Uint8List(size);
    final gray = Uint8List(size);

    for (var i = 0; i < size; i++) {
      final r = rgb[i * 3];
      final g = rgb[i * 3 + 1];
      final b = rgb[i * 3 + 2];
      gray[i] = ((77 * r + 150 * g + 29 * b) >> 8);

      final (h, s, v) = _rgbToOpenCvHsv(r, g, b);
      if (h >= 35 && h <= 95 && s >= 30 && v >= 45) {
        green[i] = 255;
      }
      if (s <= 95 && v >= 135) {
        white[i] = 255;
      }
      if (h >= 12 && h <= 42 && s >= 45 && v >= 120) {
        yellow[i] = 255;
      }
    }

    // 形态学滤波 + 提取最大绿地连通域（球场主体）
    var courtMask = _morphOpen(green, width, height, 2);
    courtMask = _morphClose(courtMask, width, height, 6);
    courtMask = _largestConnectedComponent(courtMask, width, height, 0.08);

    final courtRoi = _dilate(courtMask, width, height, 5);
    final edges = _sobelEdges(gray, width, height, 55);

    final merged = Uint8List(size);
    final refMask = Uint8List(size);
    for (var i = 0; i < size; i++) {
      if (courtRoi[i] == 0) continue;
      if (white[i] > 0 || edges[i] > 0) merged[i] = 255;
      if (white[i] > 0 || yellow[i] > 0) refMask[i] = 255;
    }

    return (
      _morphClose(merged, width, height, 1),
      _morphClose(refMask, width, height, 1),
    );
  }

  /// 基于标准霍夫累加器 + 掩码回溯提取最长连续线段（分为水平线与侧边线）。
  (List<_LineSegment>, List<_LineSegment>) _detectLineSegments(
    Uint8List mask,
    int width,
    int height,
  ) {
    final minLineLen = math.max(24.0, math.min(width, height) * 0.10);
    final maxGap = math.max(8, (math.min(width, height) * 0.045).round());
    final edgeMargin = math.max(5.0, math.min(width, height) * 0.02);

    // 收集边界点（按步长采样加速移动端检测）
    final xs = <int>[];
    final ys = <int>[];
    for (var y = 1; y < height - 1; y++) {
      final row = y * width;
      for (var x = 1; x < width - 1; x++) {
        if (mask[row + x] > 0) {
          xs.add(x);
          ys.add(y);
        }
      }
    }
    if (xs.length < 30) return (<_LineSegment>[], <_LineSegment>[]);

    const angleBins = 180;
    final diag = math.sqrt(width * width + height * height).ceil();
    final rhoCount = diag * 2 + 1;
    final acc = Int32List(angleBins * rhoCount);

    final cosTable = Float64List(angleBins);
    final sinTable = Float64List(angleBins);
    for (var t = 0; t < angleBins; t++) {
      final rad = t * math.pi / 180.0;
      cosTable[t] = math.cos(rad);
      sinTable[t] = math.sin(rad);
    }

    // 仅投票关注的角度区间（水平线法向 ~90°±16°，侧边线法向 0..45° & 135..179°）
    final validThetas = <int>[];
    for (var t = 0; t < angleBins; t++) {
      final lineAngle = (t + 90) % 180;
      final isHorizontal = math.min(lineAngle, 180 - lineAngle) <= 16;
      final isSide = lineAngle >= 45 && lineAngle <= 135;
      if (isHorizontal || isSide) validThetas.add(t);
    }

    final step = xs.length > 25000 ? 2 : 1;
    for (var i = 0; i < xs.length; i += step) {
      final x = xs[i];
      final y = ys[i];
      for (final t in validThetas) {
        final rho = (x * cosTable[t] + y * sinTable[t]).round() + diag;
        acc[t * rhoCount + rho]++;
      }
    }

    // 提取局部极大峰值
    final threshold = math.max(18, (minLineLen * 0.45 / step).round());
    final peaks = <(int votes, int theta, int rho)>[];
    for (final t in validThetas) {
      final base = t * rhoCount;
      for (var r = 2; r < rhoCount - 2; r++) {
        final v = acc[base + r];
        if (v < threshold) continue;
        if (v >= acc[base + r - 1] &&
            v >= acc[base + r + 1] &&
            v >= acc[base + r - 2] &&
            v >= acc[base + r + 2]) {
          peaks.add((v, t, r - diag));
        }
      }
    }
    peaks.sort((a, b) => b.$1.compareTo(a.$1));

    final horizontals = <_LineSegment>[];
    final sides = <_LineSegment>[];
    final maxPeaks = math.min(peaks.length, 160);

    for (var p = 0; p < maxPeaks; p++) {
      final (_, t, rho) = peaks[p];
      final segments = _extractSegmentsAlongLine(
        mask: mask,
        width: width,
        height: height,
        cosT: cosTable[t],
        sinT: sinTable[t],
        rho: rho.toDouble(),
        minLength: minLineLen,
        maxGap: maxGap,
      );
      for (final seg in segments) {
        if (math.min(seg.x1, seg.x2) <= edgeMargin ||
            math.max(seg.x1, seg.x2) >= width - 1 - edgeMargin ||
            math.min(seg.y1, seg.y2) <= edgeMargin ||
            math.max(seg.y1, seg.y2) >= height - 1 - edgeMargin) {
          continue;
        }
        if (math.min(seg.angleDeg, 180.0 - seg.angleDeg) <= 16.0) {
          horizontals.add(seg);
        } else if (seg.angleDeg >= 45.0 && seg.angleDeg <= 135.0) {
          sides.add(seg);
        }
      }
    }

    return (
      _dedupeLines(horizontals, isHorizontal: true, maxCount: 14),
      _dedupeLines(sides, isHorizontal: false, maxCount: 18),
    );
  }

  List<_LineSegment> _extractSegmentsAlongLine({
    required Uint8List mask,
    required int width,
    required int height,
    required double cosT,
    required double sinT,
    required double rho,
    required double minLength,
    required int maxGap,
  }) {
    final result = <_LineSegment>[];
    final dirX = -sinT;
    final dirY = cosT;
    final x0 = cosT * rho;
    final y0 = sinT * rho;
    final maxSpan = math.sqrt(width * width + height * height).ceil();

    double? startX, startY, endX, endY;
    var gap = 0;

    void flush() {
      final sx = startX;
      final sy = startY;
      final ex = endX;
      final ey = endY;
      if (sx != null && ex != null && sy != null && ey != null) {
        final dx = ex - sx;
        final dy = ey - sy;
        final len = math.sqrt(dx * dx + dy * dy);
        if (len >= minLength) {
          var angle = math.atan2(dy, dx) * 180.0 / math.pi;
          angle = ((angle % 180.0) + 180.0) % 180.0;
          result.add(_LineSegment(
            x1: sx,
            y1: sy,
            x2: ex,
            y2: ey,
            length: len,
            midX: (sx + ex) / 2.0,
            midY: (sy + ey) / 2.0,
            angleDeg: angle,
          ));
        }
      }
      startX = startY = endX = endY = null;
      gap = 0;
    }

    for (var s = -maxSpan; s <= maxSpan; s++) {
      final px = (x0 + dirX * s).round();
      final py = (y0 + dirY * s).round();
      if (px < 0 || px >= width || py < 0 || py >= height) {
        if (startX != null) {
          gap++;
          if (gap > maxGap) flush();
        }
        continue;
      }

      // 3x3 邻域容差检查
      var hit = mask[py * width + px] > 0;
      if (!hit && px > 0 && px + 1 < width && py > 0 && py + 1 < height) {
        hit = mask[py * width + px - 1] > 0 ||
            mask[py * width + px + 1] > 0 ||
            mask[(py - 1) * width + px] > 0 ||
            mask[(py + 1) * width + px] > 0;
      }

      if (hit) {
        if (startX == null) {
          startX = px.toDouble();
          startY = py.toDouble();
        }
        endX = px.toDouble();
        endY = py.toDouble();
        gap = 0;
      } else if (startX != null) {
        gap++;
        if (gap > maxGap) flush();
      }
    }
    flush();
    return result;
  }

  List<_LineSegment> _dedupeLines(
    List<_LineSegment> lines, {
    required bool isHorizontal,
    required int maxCount,
  }) {
    final sorted = List<_LineSegment>.from(lines)
      ..sort((a, b) => b.length.compareTo(a.length));
    final selected = <_LineSegment>[];
    final bandThresh = isHorizontal ? 9.0 : 11.0;
    final angleThresh = isHorizontal ? 8.0 : 10.0;

    for (final line in sorted) {
      var duplicate = false;
      for (final existing in selected) {
        final sameBand = isHorizontal
            ? (line.midY - existing.midY).abs() < bandThresh
            : (line.midX - existing.midX).abs() < bandThresh;
        final angleDiff = (line.angleDeg - existing.angleDeg).abs();
        final sameAngle = math.min(angleDiff, 180.0 - angleDiff) < angleThresh;
        if (sameBand && sameAngle) {
          duplicate = true;
          break;
        }
      }
      if (!duplicate) {
        selected.add(line);
        if (selected.length >= maxCount) break;
      }
    }
    return selected;
  }

  /// 13 维几何 + 水平分布 + 距离场综合评分体系（与 Python _score_court_quad 对齐）。
  (double, Map<String, dynamic>)? _scoreCourtQuad({
    required CourtCorners corners,
    required int width,
    required int height,
    required (_LineSegment, _LineSegment, _LineSegment, _LineSegment) lines,
    required Uint8List lineMask,
    required List<_LineSegment> horizontalLines,
    required LineSupportField lineSupport,
  }) {
    final pts = corners.asList;
    for (final p in pts) {
      if (p.x < 4 || p.x > width - 5 || p.y < 4 || p.y > height - 5) {
        return null;
      }
    }
    if (!_isConvexQuad(pts)) return null;

    final area = _polygonArea(pts);
    final imageArea = (width * height).toDouble();
    if (area < imageArea * 0.12) return null;

    final topW = corners.topLeft.distanceTo(corners.topRight);
    final botW = corners.bottomLeft.distanceTo(corners.bottomRight);
    final leftH = corners.topLeft.distanceTo(corners.bottomLeft);
    final rightH = corners.topRight.distanceTo(corners.bottomRight);
    final avgH = (leftH + rightH) / 2.0;

    if (math.min(topW, math.min(botW, avgH)) <= 1.0) return null;
    if (avgH < height * 0.34) return null;
    if (botW < topW * 0.82) return null;

    final centerX = (pts[0].x + pts[1].x + pts[2].x + pts[3].x) / 4.0;
    final centerY = (pts[0].y + pts[1].y + pts[2].y + pts[3].y) / 4.0;
    final topY = (corners.topLeft.y + corners.topRight.y) / 2.0;
    final botY = (corners.bottomLeft.y + corners.bottomRight.y) / 2.0;
    final widthRatio = topW / botW;

    if (centerX < width * 0.36 ||
        centerX > width * 0.76 ||
        centerY < height * 0.45 ||
        centerY > height * 0.88) {
      return null;
    }
    if (topY < height * 0.15 || botY < height * 0.65) return null;
    if (widthRatio < 0.42 || widthRatio > 0.96) return null;

    var minEdgeDist = double.infinity;
    for (final p in pts) {
      minEdgeDist = math.min(minEdgeDist, p.x);
      minEdgeDist = math.min(minEdgeDist, width - 1 - p.x);
      minEdgeDist = math.min(minEdgeDist, p.y);
      minEdgeDist = math.min(minEdgeDist, height - 1 - p.y);
    }
    final edgeLimit = math.max(5.0, math.min(width, height) * 0.02);
    if (minEdgeDist < edgeLimit) return null;

    final leftDx = corners.bottomLeft.x - corners.topLeft.x;
    final rightDx = corners.bottomRight.x - corners.topRight.x;
    if (leftDx > width * 0.16 || rightDx < -width * 0.16) return null;

    final (topLine, bottomLine, leftLine, rightLine) = lines;

    final areaScore = math.min(area / (imageArea * 0.42), 1.0) * 44.0;
    final heightScore = math.min(avgH / (height * 0.62), 1.0) * 22.0;
    final perspectiveScore =
        (1.0 - math.min((widthRatio - 0.66).abs() / 0.25, 1.0)) * 16.0;
    final centerXScore =
        (1.0 - math.min((centerX - width * 0.50).abs() / (width * 0.24), 1.0)) *
            18.0;
    final centerYScore = (1.0 -
            math.min((centerY - height * 0.68).abs() / (height * 0.22), 1.0)) *
        8.0;
    final bottomScore =
        math.min(math.max((botY / height - 0.70) / 0.20, 0.0), 1.0) * 8.0;
    final edgeScore =
        math.min(minEdgeDist / (math.min(width, height) * 0.08), 1.0) * 6.0;
    final lineScore = math.min(
            (topLine.length +
                    bottomLine.length +
                    leftLine.length +
                    rightLine.length) /
                (width * 2.0 + height),
            1.0) *
        6.0;

    final hSupport = (_horizontalSegmentSupport(
                topLine, corners.topLeft, corners.topRight, width) +
            _horizontalSegmentSupport(
                bottomLine, corners.bottomLeft, corners.bottomRight, width)) /
        2.0;
    final sSupport = (_sideSegmentSupport(
                leftLine, corners.topLeft, corners.bottomLeft, height) +
            _sideSegmentSupport(
                rightLine, corners.topRight, corners.bottomRight, height)) /
        2.0;
    final supportScore = (hSupport * 0.55 + sSupport * 0.45) * 24.0;

    final topMin = math.min(topLine.x1, topLine.x2);
    final topMax = math.max(topLine.x1, topLine.x2);
    final botMin = math.min(bottomLine.x1, bottomLine.x2);
    final botMax = math.max(bottomLine.x1, bottomLine.x2);
    final topEndpointAlign = 1.0 -
        math.min(
            ((corners.topLeft.x - topMin).abs() +
                    (corners.topRight.x - topMax).abs()) /
                math.max(width * 0.34, 1.0),
            1.0);
    final botEndpointAlign = 1.0 -
        math.min(
            ((corners.bottomLeft.x - botMin).abs() +
                    (corners.bottomRight.x - botMax).abs()) /
                math.max(width * 0.34, 1.0),
            1.0);
    final endpointAlignValue = (topEndpointAlign + botEndpointAlign) / 2.0;
    final endpointAlignScore = endpointAlignValue * 44.0;

    final leftRefSup = _referenceSegmentSupport(leftLine, lineSupport);
    final rightRefSup = _referenceSegmentSupport(rightLine, lineSupport);
    final cleanSideVal = math.min(leftRefSup, rightRefSup);
    final cleanSideScore = math.min(1.0, cleanSideVal / 0.75) * 42.0;

    final patternVal =
        _horizontalPatternScore(corners, horizontalLines, height);
    final (refVal, refDetails) =
        _courtReference.scoreLineSupport(corners, lineSupport);

    final alignmentVal = refDetails['reference_coverage'] as double? ?? refVal;
    final alignmentScore = alignmentVal * 10.0;
    final patternScore = patternVal * 110.0;
    final refScore = refVal * 18.0;

    final totalScore = areaScore +
        heightScore +
        perspectiveScore +
        centerXScore +
        centerYScore +
        bottomScore +
        edgeScore +
        lineScore +
        supportScore +
        endpointAlignScore +
        cleanSideScore +
        alignmentScore +
        patternScore +
        refScore;

    return (
      totalScore,
      {
        'alignment_score': double.parse(alignmentVal.toStringAsFixed(4)),
        'horizontal_pattern_score': double.parse(patternVal.toStringAsFixed(4)),
        'endpoint_alignment_score':
            double.parse(endpointAlignValue.toStringAsFixed(4)),
        'clean_side_support_score':
            double.parse(cleanSideVal.toStringAsFixed(4)),
        ...refDetails,
      }
    );
  }

  double _horizontalPatternScore(
    CourtCorners corners,
    List<_LineSegment> horizontals,
    int height,
  ) {
    if (horizontals.isEmpty) return 0.0;
    final matrix = HomographyMatrix.fromPointPairs(
      _courtReference.courtCorners,
      corners.asList,
    );
    if (matrix == null) return 0.0;

    const expectedYs = [0.0, 0.76, 4.72, 6.7, 8.68, 12.64, 13.4];
    const weights = [5.0, 4.0, 1.6, 0.8, 1.6, 4.0, 5.0];
    final tol = math.max(6.0, height * 0.022);

    var weighted = 0.0;
    var totalW = 0.0;
    for (var i = 0; i < expectedYs.length; i++) {
      final p1 = matrix.transform(Point2D(0, expectedYs[i]));
      final p2 = matrix.transform(Point2D(6.1, expectedYs[i]));
      final expectedY = (p1.y + p2.y) / 2.0;
      var nearest = double.infinity;
      for (final h in horizontals) {
        final d = (h.midY - expectedY).abs();
        if (d < nearest) nearest = d;
      }
      weighted += math.max(0.0, 1.0 - nearest / tol) * weights[i];
      totalW += weights[i];
    }
    return weighted / totalW;
  }

  double _horizontalSegmentSupport(
    _LineSegment line,
    Point2D left,
    Point2D right,
    int width,
  ) {
    final segMin = math.min(line.x1, line.x2);
    final segMax = math.max(line.x1, line.x2);
    final qMin = math.min(left.x, right.x);
    final qMax = math.max(left.x, right.x);
    final overshoot = math.max(0.0, segMin - qMin) + math.max(0.0, qMax - segMax);
    return math.max(0.0, 1.0 - overshoot / math.max(1.0, width * 0.20));
  }

  double _sideSegmentSupport(
    _LineSegment line,
    Point2D top,
    Point2D bottom,
    int height,
  ) {
    final segMin = math.min(line.y1, line.y2);
    final segMax = math.max(line.y1, line.y2);
    final qMin = math.min(top.y, bottom.y);
    final qMax = math.max(top.y, bottom.y);
    final overshoot = math.max(0.0, segMin - qMin) + math.max(0.0, qMax - segMax);
    return math.max(0.0, 1.0 - overshoot / math.max(1.0, height * 0.16));
  }

  double _referenceSegmentSupport(_LineSegment line, LineSupportField support) {
    if (line.length < 1.0) return 0.0;
    final sampleCount = math.max(18, (line.length / 4.0).floor());
    var scoreSum = 0.0;
    var hitCount = 0;
    var validCount = 0;
    for (var i = 0; i < sampleCount; i++) {
      final t = sampleCount == 1 ? 0.0 : i / (sampleCount - 1);
      final x = (line.x1 + (line.x2 - line.x1) * t).round();
      final y = (line.y1 + (line.y2 - line.y1) * t).round();
      if (x < 0 || x >= support.width || y < 0 || y >= support.height) continue;
      validCount++;
      final d = support.distanceAt(x, y);
      scoreSum += 1.0 - (d / support.tolerance).clamp(0.0, 1.0);
      if (d <= support.tolerance) hitCount++;
    }
    if (validCount / sampleCount < 0.35) return 0.0;
    return 0.65 * (scoreSum / validCount) + 0.35 * (hitCount / validCount);
  }

  (_LineSegment, _LineSegment, _LineSegment, _LineSegment) _promoteFarBaseline(
    (_LineSegment, _LineSegment, _LineSegment, _LineSegment) lines,
    List<_LineSegment> horizontals,
    int height,
  ) {
    final (topLine, bottomLine, leftLine, rightLine) = lines;
    final topY = topLine.midY;
    final candidates = <_LineSegment>[];

    var nextGap = height.toDouble();
    for (final other in horizontals) {
      if (other.midY > topY) {
        nextGap = math.min(nextGap, other.midY - topY);
      }
    }

    for (final line in horizontals) {
      final gap = topY - line.midY;
      if (gap <= height * 0.04 || gap >= height * 0.09) continue;
      if (line.midY < height * 0.20) continue;
      if (line.length < topLine.length * 0.65) continue;
      if (gap > nextGap * 0.9) continue;
      candidates.add(line);
    }

    if (candidates.isEmpty) return lines;
    candidates.sort((a, b) => b.length.compareTo(a.length));
    return (candidates.first, bottomLine, leftLine, rightLine);
  }

  Point2D? _lineIntersection(_LineSegment a, _LineSegment b) {
    final denom = (a.x1 - a.x2) * (b.y1 - b.y2) - (a.y1 - a.y2) * (b.x1 - b.x2);
    if (denom.abs() < 1e-6) return null;
    final detA = a.x1 * a.y2 - a.y1 * a.x2;
    final detB = b.x1 * b.y2 - b.y1 * b.x2;
    final px = (detA * (b.x1 - b.x2) - (a.x1 - a.x2) * detB) / denom;
    final py = (detA * (b.y1 - b.y2) - (a.y1 - a.y2) * detB) / denom;
    return Point2D(px, py);
  }

  double _polygonArea(List<Point2D> pts) {
    var sum = 0.0;
    for (var i = 0; i < pts.length; i++) {
      final next = pts[(i + 1) % pts.length];
      sum += pts[i].x * next.y - next.x * pts[i].y;
    }
    return sum.abs() * 0.5;
  }

  bool _isConvexQuad(List<Point2D> pts) {
    double? sign;
    for (var i = 0; i < 4; i++) {
      final a = pts[i];
      final b = pts[(i + 1) % 4];
      final c = pts[(i + 2) % 4];
      final cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x);
      if (cross.abs() < 1e-4) return false;
      if (sign == null) {
        sign = cross > 0 ? 1.0 : -1.0;
      } else if ((cross > 0 ? 1.0 : -1.0) != sign) {
        return false;
      }
    }
    return true;
  }

  /// OpenCV 规范 HSV 转换：H ∈ [0, 179], S ∈ [0, 255], V ∈ [0, 255]
  (int, int, int) _rgbToOpenCvHsv(int r, int g, int b) {
    final maxC = math.max(r, math.max(g, b));
    final minC = math.min(r, math.min(g, b));
    final delta = maxC - minC;
    final v = maxC;
    final s = maxC == 0 ? 0 : ((delta * 255) ~/ maxC);
    double h = 0;
    if (delta > 0) {
      if (maxC == r) {
        h = 30.0 * (((g - b) / delta) % 6.0);
      } else if (maxC == g) {
        h = 30.0 * (((b - r) / delta) + 2.0);
      } else {
        h = 30.0 * (((r - g) / delta) + 4.0);
      }
      if (h < 0) h += 180.0;
    }
    return (h.round().clamp(0, 179), s.clamp(0, 255), v.clamp(0, 255));
  }

  Uint8List _resizeToRgb(FrameImage src, int dstW, int dstH) {
    if (src.width == dstW &&
        src.height == dstH &&
        src.format == FramePixelFormat.rgb888) {
      return src.bytes;
    }
    final imageObj = img.Image.fromBytes(
      width: src.width,
      height: src.height,
      bytes: src.bytes.buffer,
      numChannels: src.channels,
      order: src.format == FramePixelFormat.bgr888
          ? img.ChannelOrder.bgr
          : (src.format == FramePixelFormat.rgba8888
              ? img.ChannelOrder.rgba
              : img.ChannelOrder.rgb),
    );
    final resized = img.copyResize(
      imageObj,
      width: dstW,
      height: dstH,
      interpolation: img.Interpolation.linear,
    );
    final out = Uint8List(dstW * dstH * 3);
    var offset = 0;
    for (var y = 0; y < dstH; y++) {
      for (var x = 0; x < dstW; x++) {
        final px = resized.getPixel(x, y);
        out[offset++] = px.r.toInt();
        out[offset++] = px.g.toInt();
        out[offset++] = px.b.toInt();
      }
    }
    return out;
  }

  Uint8List _sobelEdges(Uint8List gray, int w, int h, int thresh) {
    final out = Uint8List(w * h);
    for (var y = 1; y < h - 1; y++) {
      final r0 = (y - 1) * w;
      final r1 = y * w;
      final r2 = (y + 1) * w;
      for (var x = 1; x < w - 1; x++) {
        final gx = -gray[r0 + x - 1] +
            gray[r0 + x + 1] -
            2 * gray[r1 + x - 1] +
            2 * gray[r1 + x + 1] -
            gray[r2 + x - 1] +
            gray[r2 + x + 1];
        final gy = -gray[r0 + x - 1] -
            2 * gray[r0 + x] -
            gray[r0 + x + 1] +
            gray[r2 + x - 1] +
            2 * gray[r2 + x] +
            gray[r2 + x + 1];
        if (gx.abs() + gy.abs() >= thresh * 2) {
          out[r1 + x] = 255;
        }
      }
    }
    return out;
  }

  Uint8List _dilate(Uint8List src, int w, int h, int radius) {
    final tmp = Uint8List(w * h);
    for (var y = 0; y < h; y++) {
      final row = y * w;
      var run = 0;
      for (var x = 0; x < w + radius; x++) {
        if (x < w && src[row + x] > 0) run++;
        final left = x - 2 * radius - 1;
        if (left >= 0 && src[row + left] > 0) run--;
        final cx = x - radius;
        if (cx >= 0 && cx < w && run > 0) tmp[row + cx] = 255;
      }
    }
    final out = Uint8List(w * h);
    for (var x = 0; x < w; x++) {
      var run = 0;
      for (var y = 0; y < h + radius; y++) {
        if (y < h && tmp[y * w + x] > 0) run++;
        final top = y - 2 * radius - 1;
        if (top >= 0 && tmp[top * w + x] > 0) run--;
        final cy = y - radius;
        if (cy >= 0 && cy < h && run > 0) out[cy * w + x] = 255;
      }
    }
    return out;
  }

  Uint8List _erode(Uint8List src, int w, int h, int radius) {
    final tmp = Uint8List(w * h);
    for (var y = 0; y < h; y++) {
      final row = y * w;
      var zeros = 0;
      for (var x = 0; x < w + radius; x++) {
        if (x < w && src[row + x] == 0) zeros++;
        final left = x - 2 * radius - 1;
        if (left >= 0 && src[row + left] == 0) zeros--;
        final cx = x - radius;
        if (cx >= 0 && cx < w) {
          final insideBounds = cx >= radius && cx < w - radius;
          if (insideBounds && zeros == 0) tmp[row + cx] = 255;
        }
      }
    }
    final out = Uint8List(w * h);
    for (var x = 0; x < w; x++) {
      var zeros = 0;
      for (var y = 0; y < h + radius; y++) {
        if (y < h && tmp[y * w + x] == 0) zeros++;
        final top = y - 2 * radius - 1;
        if (top >= 0 && tmp[top * w + x] == 0) zeros--;
        final cy = y - radius;
        if (cy >= 0 && cy < h) {
          final insideBounds = cy >= radius && cy < h - radius;
          if (insideBounds && zeros == 0) out[cy * w + x] = 255;
        }
      }
    }
    return out;
  }

  Uint8List _morphOpen(Uint8List src, int w, int h, int r) =>
      _dilate(_erode(src, w, h, r), w, h, r);

  Uint8List _morphClose(Uint8List src, int w, int h, int r) =>
      _erode(_dilate(src, w, h, r), w, h, r);

  Uint8List _largestConnectedComponent(
    Uint8List mask,
    int w,
    int h,
    double minAreaRatio,
  ) {
    final size = w * h;
    final labels = Int32List(size);
    var nextLabel = 1;
    var bestLabel = 0;
    var bestArea = (size * minAreaRatio).round();
    final queue = Queue<int>();

    for (var i = 0; i < size; i++) {
      if (mask[i] == 0 || labels[i] != 0) continue;
      final label = nextLabel++;
      var area = 0;
      labels[i] = label;
      queue.add(i);

      while (queue.isNotEmpty) {
        final cur = queue.removeFirst();
        area++;
        final cx = cur % w;
        final cy = cur ~/ w;
        if (cx > 0 && mask[cur - 1] > 0 && labels[cur - 1] == 0) {
          labels[cur - 1] = label;
          queue.add(cur - 1);
        }
        if (cx + 1 < w && mask[cur + 1] > 0 && labels[cur + 1] == 0) {
          labels[cur + 1] = label;
          queue.add(cur + 1);
        }
        if (cy > 0 && mask[cur - w] > 0 && labels[cur - w] == 0) {
          labels[cur - w] = label;
          queue.add(cur - w);
        }
        if (cy + 1 < h && mask[cur + w] > 0 && labels[cur + w] == 0) {
          labels[cur + w] = label;
          queue.add(cur + w);
        }
      }

      if (area > bestArea) {
        bestArea = area;
        bestLabel = label;
      }
    }

    if (bestLabel == 0) return mask;
    final out = Uint8List(size);
    for (var i = 0; i < size; i++) {
      if (labels[i] == bestLabel) out[i] = 255;
    }
    return out;
  }
}
