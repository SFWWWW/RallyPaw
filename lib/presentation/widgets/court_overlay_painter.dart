import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/constants/court_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../domain/algorithms/court_mapper.dart';
import '../../domain/models/court_models.dart';
import '../../domain/models/point2d.dart';
import '../../domain/models/pose_models.dart';

/// 通用视频帧/模板图叠加层绘制器：
/// 支持独立开关：球场标准投影线、4角点手柄、蓝色姿态 ROI、COCO 骨架、
/// 上/下场球员轨迹、羽毛球渐变半径轨迹与右上角迷你球场轨迹图。
class CourtOverlayPainter extends CustomPainter {
  CourtOverlayPainter({
    required this.sourceWidth,
    required this.sourceHeight,
    this.corners = const [],
    this.roi,
    this.poses = const [],
    this.shuttleTrajectory = const [],
    this.upperImageTrajectory = const [],
    this.lowerImageTrajectory = const [],
    this.upperCourtTrajectory = const [],
    this.lowerCourtTrajectory = const [],
    this.showCourtLines = true,
    this.showCornerHandles = true,
    this.showPoseRoi = true,
    this.showSkeletons = true,
    this.showPlayerTrajectories = true,
    this.showShuttlecockTrajectory = true,
    this.showMiniCourtOverlay = false,
    this.activeCornerIndex,
  });

  final double sourceWidth;
  final double sourceHeight;
  final List<Point2D> corners;
  final Rect2D? roi;
  final List<PlayerPose> poses;
  final List<Point2D> shuttleTrajectory;
  final List<Point2D> upperImageTrajectory;
  final List<Point2D> lowerImageTrajectory;
  final List<Point2D> upperCourtTrajectory;
  final List<Point2D> lowerCourtTrajectory;

  final bool showCourtLines;
  final bool showCornerHandles;
  final bool showPoseRoi;
  final bool showSkeletons;
  final bool showPlayerTrajectories;
  final bool showShuttlecockTrajectory;
  final bool showMiniCourtOverlay;
  final int? activeCornerIndex;

  @override
  void paint(Canvas canvas, Size size) {
    if (sourceWidth <= 0 || sourceHeight <= 0) return;
    final sx = size.width / sourceWidth;
    final sy = size.height / sourceHeight;

    Offset toCanvas(Point2D p) => Offset(p.x * sx, p.y * sy);

    // 1. 球场标准 13 条线投影
    if (showCourtLines && corners.length == 4) {
      try {
        final mapper = CourtMapper(CourtCorners.fromList(corners));
        for (final line in mapper.overlayLines) {
          final paint = Paint()
            ..color = line.weight >= 1.3
                ? AppColors.courtGreen
                : AppColors.courtGreen.withValues(alpha: 0.78)
            ..strokeWidth = line.weight >= 1.3 ? 2.6 : 1.5
            ..style = PaintingStyle.stroke;
          canvas.drawLine(toCanvas(line.start), toCanvas(line.end), paint);
        }
      } catch (_) {}
    } else if (showCourtLines && corners.length > 1) {
      final path = Path()..moveTo(corners.first.x * sx, corners.first.y * sy);
      for (var i = 1; i < corners.length; i++) {
        path.lineTo(corners[i].x * sx, corners[i].y * sy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = Colors.amberAccent
          ..strokeWidth = 2.2
          ..style = PaintingStyle.stroke,
      );
    }

    // 2. 蓝色姿态检测 ROI 框
    if (showPoseRoi && roi != null) {
      final rect = Rect.fromLTRB(
        roi!.x1 * sx,
        roi!.y1 * sy,
        roi!.x2 * sx,
        roi!.y2 * sy,
      );
      canvas.drawRect(
        rect,
        Paint()
          ..color = AppColors.roiBlue
          ..strokeWidth = 2.2
          ..style = PaintingStyle.stroke,
      );
    }

    // 3. 球员骨架 (COCO 17)
    if (showSkeletons && poses.isNotEmpty) {
      final bonePaint = Paint()
        ..color = const Color(0xFF00BFFF)
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round;
      final jointPaint = Paint()
        ..color = const Color(0xFFFF8000)
        ..style = PaintingStyle.fill;

      for (final pose in poses) {
        final kps = pose.keypoints;
        for (final (a, b) in CourtConstants.cocoSkeletonConnections) {
          if (a >= kps.length || b >= kps.length) continue;
          if (kps[a].isValid && kps[b].isValid) {
            canvas.drawLine(
              toCanvas(kps[a].point),
              toCanvas(kps[b].point),
              bonePaint,
            );
          }
        }
        for (final kp in kps) {
          if (kp.isValid) {
            canvas.drawCircle(toCanvas(kp.point), 3.2, jointPaint);
          }
        }
      }
    }

    // 4. 球员移动轨迹（上半场黄青色，下半场品红色）
    if (showPlayerTrajectories) {
      _drawTrajectory(
        canvas,
        upperImageTrajectory,
        toCanvas,
        AppColors.upperPlayerYellowCyan,
        minR: 2.0,
        maxR: 5.0,
      );
      _drawTrajectory(
        canvas,
        lowerImageTrajectory,
        toCanvas,
        AppColors.lowerPlayerMagenta,
        minR: 2.0,
        maxR: 5.0,
      );
    }

    // 5. 羽毛球飞行轨迹（渐变半径 3~7px + 最新点橙色高亮）
    if (showShuttlecockTrajectory && shuttleTrajectory.isNotEmpty) {
      _drawTrajectory(
        canvas,
        shuttleTrajectory,
        toCanvas,
        const Color(0xFFFF6C57),
        minR: 2.5,
        maxR: 6.0,
      );
      canvas.drawCircle(
        toCanvas(shuttleTrajectory.last),
        6.5,
        Paint()..color = AppColors.shuttleAmber,
      );
    }

    // 6. 球场 4 角点编号手柄（选中微调点时改为精准亮黄色十字准星，方便对准白线）
    if (showCornerHandles) {
      for (var i = 0; i < corners.length; i++) {
        final c = toCanvas(corners[i]);
        final isActive = activeCornerIndex == i;
        if (isActive) {
          final crosshairPaint = Paint()
            ..color = const Color(0xFFFFD54F)
            ..strokeWidth = 1.6;
          canvas.drawLine(
            Offset(c.dx - 16, c.dy),
            Offset(c.dx - 4, c.dy),
            crosshairPaint,
          );
          canvas.drawLine(
            Offset(c.dx + 4, c.dy),
            Offset(c.dx + 16, c.dy),
            crosshairPaint,
          );
          canvas.drawLine(
            Offset(c.dx, c.dy - 16),
            Offset(c.dx, c.dy - 4),
            crosshairPaint,
          );
          canvas.drawLine(
            Offset(c.dx, c.dy + 4),
            Offset(c.dx, c.dy + 16),
            crosshairPaint,
          );
          canvas.drawCircle(
            c,
            11,
            Paint()
              ..color = const Color(0xFFFFD54F)
              ..strokeWidth = 2.2
              ..style = PaintingStyle.stroke,
          );
          canvas.drawCircle(
            c,
            2.2,
            Paint()..color = Colors.redAccent,
          );
        } else {
          canvas.drawCircle(
            c,
            9,
            Paint()..color = Colors.redAccent.withValues(alpha: 0.9),
          );
          canvas.drawCircle(
            c,
            9,
            Paint()
              ..color = Colors.white
              ..strokeWidth = 2
              ..style = PaintingStyle.stroke,
          );
          final tp = TextPainter(
            text: TextSpan(
              text: '${i + 1}',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2));
        }
      }
    }

    // 7. 右上角迷你球场轨迹图（对标 CourtTrajectoryVisualizer）
    if (showMiniCourtOverlay) {
      _drawMiniCourt(canvas, size);
    }
  }

  void _drawTrajectory(
    Canvas canvas,
    List<Point2D> pts,
    Offset Function(Point2D) toCanvas,
    Color color, {
    required double minR,
    required double maxR,
  }) {
    if (pts.isEmpty) return;
    final n = pts.length;
    for (var i = 0; i < n; i++) {
      final frac = n == 1 ? 1.0 : i / (n - 1);
      final r = minR + frac * (maxR - minR);
      final alpha = (0.3 + 0.7 * frac).clamp(0.0, 1.0);
      canvas.drawCircle(
        toCanvas(pts[i]),
        r,
        Paint()..color = color.withValues(alpha: alpha),
      );
    }
  }

  void _drawMiniCourt(Canvas canvas, Size size) {
    final miniH = math.min(size.height * 0.42, 180.0);
    final miniW = miniH * (CourtConstants.courtWidth / CourtConstants.courtLength);
    final rect = Rect.fromLTWH(size.width - miniW - 12, 12, miniW, miniH);

    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(8)),
      Paint()..color = Colors.black.withValues(alpha: 0.65),
    );

    final inner = rect.deflate(6);
    final linePaint = Paint()
      ..color = Colors.white54
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;
    canvas.drawRect(inner, linePaint);
    canvas.drawLine(
      Offset(inner.left, inner.center.dy),
      Offset(inner.right, inner.center.dy),
      linePaint,
    );

    Offset mapCourt(Point2D pt) {
      final nx = (pt.x / CourtConstants.courtWidth).clamp(0.0, 1.0);
      final ny = (pt.y / CourtConstants.courtLength).clamp(0.0, 1.0);
      return Offset(inner.left + nx * inner.width, inner.top + ny * inner.height);
    }

    _drawTrajectory(
      canvas,
      upperCourtTrajectory,
      mapCourt,
      AppColors.upperPlayerYellowCyan,
      minR: 1.5,
      maxR: 3.5,
    );
    _drawTrajectory(
      canvas,
      lowerCourtTrajectory,
      mapCourt,
      AppColors.lowerPlayerMagenta,
      minR: 1.5,
      maxR: 3.5,
    );
  }

  @override
  bool shouldRepaint(covariant CourtOverlayPainter oldDelegate) => true;
}
