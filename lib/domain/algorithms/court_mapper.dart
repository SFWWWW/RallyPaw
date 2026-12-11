import 'dart:math' as math;
import 'dart:typed_data';

import '../../core/constants/court_constants.dart';
import '../models/court_models.dart';
import '../models/point2d.dart';

/// 3x3 透视变换矩阵工具（列主元高斯消元求解 8-DoF Homography，
/// 数值精度与 OpenCV cv2.getPerspectiveTransform 完全一致）。
class HomographyMatrix {
  HomographyMatrix(this.m) : assert(m.length == 9);

  /// 行优先存储的 3x3 矩阵 [h00, h01, h02, h10, h11, h12, h20, h21, h22]
  final Float64List m;

  /// 根据 4 组对应点求解透视变换矩阵 src -> dst。
  static HomographyMatrix? fromPointPairs(
    List<Point2D> src,
    List<Point2D> dst,
  ) {
    if (src.length != 4 || dst.length != 4) return null;

    // 构造 8x9 增广线性方程组 A * h = b
    final a = List.generate(8, (_) => Float64List(9));
    for (var i = 0; i < 4; i++) {
      final sx = src[i].x;
      final sy = src[i].y;
      final dx = dst[i].x;
      final dy = dst[i].y;

      final r1 = i * 2;
      a[r1][0] = sx;
      a[r1][1] = sy;
      a[r1][2] = 1.0;
      a[r1][3] = 0.0;
      a[r1][4] = 0.0;
      a[r1][5] = 0.0;
      a[r1][6] = -dx * sx;
      a[r1][7] = -dx * sy;
      a[r1][8] = dx;

      final r2 = i * 2 + 1;
      a[r2][0] = 0.0;
      a[r2][1] = 0.0;
      a[r2][2] = 0.0;
      a[r2][3] = sx;
      a[r2][4] = sy;
      a[r2][5] = 1.0;
      a[r2][6] = -dy * sx;
      a[r2][7] = -dy * sy;
      a[r2][8] = dy;
    }

    // 列主元高斯-约旦消元
    for (var col = 0; col < 8; col++) {
      var pivotRow = col;
      var maxVal = a[col][col].abs();
      for (var row = col + 1; row < 8; row++) {
        final v = a[row][col].abs();
        if (v > maxVal) {
          maxVal = v;
          pivotRow = row;
        }
      }
      if (maxVal < 1e-12) return null;

      if (pivotRow != col) {
        final tmp = a[col];
        a[col] = a[pivotRow];
        a[pivotRow] = tmp;
      }

      final pivot = a[col][col];
      for (var j = col; j < 9; j++) {
        a[col][j] /= pivot;
      }

      for (var row = 0; row < 8; row++) {
        if (row == col) continue;
        final factor = a[row][col];
        if (factor == 0.0) continue;
        for (var j = col; j < 9; j++) {
          a[row][j] -= factor * a[col][j];
        }
      }
    }

    final h = Float64List(9);
    for (var i = 0; i < 8; i++) {
      h[i] = a[i][8];
    }
    h[8] = 1.0;
    return HomographyMatrix(h);
  }

  Point2D transform(Point2D p) {
    final w = m[6] * p.x + m[7] * p.y + m[8];
    if (w.abs() < 1e-12) return const Point2D(0, 0);
    final x = (m[0] * p.x + m[1] * p.y + m[2]) / w;
    final y = (m[3] * p.x + m[4] * p.y + m[5]) / w;
    return Point2D(x, y);
  }

  List<Point2D> transformAll(List<Point2D> points) =>
      points.map(transform).toList(growable: false);
}

/// 羽毛球场坐标映射器（1:1 移植 badminton_analysis/court/mapper.py）。
class CourtMapper {
  CourtMapper(
    this.imageCorners, {
    this.courtWidth = CourtConstants.courtWidth,
    this.courtLength = CourtConstants.courtLength,
  }) {
    final courtPts = [
      const Point2D(0, 0),
      Point2D(courtWidth, 0),
      Point2D(courtWidth, courtLength),
      Point2D(0, courtLength),
    ];
    final imgPts = imageCorners.asList;
    final fwd = HomographyMatrix.fromPointPairs(imgPts, courtPts);
    final inv = HomographyMatrix.fromPointPairs(courtPts, imgPts);
    if (fwd == null || inv == null) {
      throw ArgumentError('Invalid degenerate court corners: $imgPts');
    }
    _matrix = fwd;
    _invMatrix = inv;
    _computeCourtOverlay();
  }

  final CourtCorners imageCorners;
  final double courtWidth;
  final double courtLength;

  late final HomographyMatrix _matrix;
  late final HomographyMatrix _invMatrix;

  late final List<ProjectedCourtLine> overlayLines;
  late final int midHeight;

  HomographyMatrix get imageToCourtMatrix => _matrix;
  HomographyMatrix get courtToImageMatrix => _invMatrix;

  /// 将图像像素坐标映射到标准球场坐标（单位：米，默认保留 2 位小数与 Python 对齐）。
  Point2D imageToCourt(Point2D point, {bool roundTo2Decimals = true}) {
    final mapped = _matrix.transform(point);
    if (!roundTo2Decimals) return mapped;
    return Point2D(
      (mapped.x * 100).round() / 100.0,
      (mapped.y * 100).round() / 100.0,
    );
  }

  /// 将标准球场坐标（米）逆投影到图像像素空间。
  Point2D courtToImage(Point2D point, {bool roundTo2Decimals = true}) {
    final mapped = _invMatrix.transform(point);
    if (!roundTo2Decimals) return mapped;
    return Point2D(
      (mapped.x * 100).round() / 100.0,
      (mapped.y * 100).round() / 100.0,
    );
  }

  /// 判断图像上的足部点是否位于合法球场范围（含外扩容差 margin 米）。
  bool isImagePointOnCourt(
    Point2D imagePoint, {
    double margin = CourtConstants.playerCourtFilterMargin,
  }) {
    final courtPos = imageToCourt(imagePoint, roundTo2Decimals: false);
    return courtPos.x >= -margin &&
        courtPos.x <= courtWidth + margin &&
        courtPos.y >= -margin &&
        courtPos.y <= courtLength + margin;
  }

  void _computeCourtOverlay() {
    final scaleX = courtWidth / CourtConstants.courtWidth;
    final scaleY = courtLength / CourtConstants.courtLength;
    final singlesMargin = CourtConstants.singlesMargin * scaleX;
    final netY = courtLength / 2.0;
    final serviceTop = netY - CourtConstants.serviceLineFromNet * scaleY;
    final serviceBottom = netY + CourtConstants.serviceLineFromNet * scaleY;
    final backServiceTop = CourtConstants.backServiceOffset * scaleY;
    final backServiceBottom =
        courtLength - CourtConstants.backServiceOffset * scaleY;
    final centerX = courtWidth / 2.0;

    ProjectedCourtLine line(
      Point2D a,
      Point2D b,
      double weight, {
      bool isNet = false,
    }) {
      return ProjectedCourtLine(
        start: courtToImage(a, roundTo2Decimals: false),
        end: courtToImage(b, roundTo2Decimals: false),
        weight: weight,
        isNet: isNet,
      );
    }

    overlayLines = [
      // 外框 4 条边
      line(const Point2D(0, 0), Point2D(courtWidth, 0), 1.35),
      line(Point2D(courtWidth, 0), Point2D(courtWidth, courtLength), 1.35),
      line(Point2D(courtWidth, courtLength), Point2D(0, courtLength), 1.35),
      line(Point2D(0, courtLength), const Point2D(0, 0), 1.35),
      // 单打边线
      line(Point2D(singlesMargin, 0), Point2D(singlesMargin, courtLength), 0.95),
      line(
        Point2D(courtWidth - singlesMargin, 0),
        Point2D(courtWidth - singlesMargin, courtLength),
        0.95,
      ),
      // 后发球线
      line(Point2D(0, backServiceTop), Point2D(courtWidth, backServiceTop), 1.0),
      line(
        Point2D(0, backServiceBottom),
        Point2D(courtWidth, backServiceBottom),
        1.0,
      ),
      // 前发球线
      line(Point2D(0, serviceTop), Point2D(courtWidth, serviceTop), 1.15),
      line(Point2D(0, serviceBottom), Point2D(courtWidth, serviceBottom), 1.15),
      // 中线
      line(Point2D(centerX, 0), Point2D(centerX, serviceTop), 0.8),
      line(Point2D(centerX, serviceBottom), Point2D(centerX, courtLength), 0.8),
      // 球网中线
      line(Point2D(0, netY), Point2D(courtWidth, netY), 0.35, isNet: true),
    ];

    final leftMid = courtToImage(Point2D(0, netY), roundTo2Decimals: false);
    final rightMid =
        courtToImage(Point2D(courtWidth, netY), roundTo2Decimals: false);
    midHeight = ((leftMid.y + rightMid.y) / 2.0).floor();
  }

  /// 根据球场四角自动扩展生成球员姿态检测 ROI（1:1 移植 compute_expanded_roi）。
  static Rect2D computeExpandedRoi(
    CourtCorners corners,
    int imageWidth,
    int imageHeight,
  ) {
    final pts = corners.asList;
    var minX = pts.first.x;
    var maxX = pts.first.x;
    for (final p in pts) {
      if (p.x < minX) minX = p.x;
      if (p.x > maxX) maxX = p.x;
    }

    final courtW = maxX - minX;
    final padX = math.max(12.0, (courtW * 0.08).floorToDouble());
    final x1 = math.max(0.0, minX.floorToDouble() - padX);
    final x2 = math.min((imageWidth - 1).toDouble(), maxX.floorToDouble() + padX);
    return Rect2D(
      x1: x1,
      y1: 0,
      x2: x2,
      y2: (imageHeight - 1).toDouble(),
    );
  }
}
