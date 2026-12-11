import 'package:flutter/material.dart';

import '../../core/constants/court_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../data/visualization/kde_heatmap_engine.dart';
import '../../domain/models/point2d.dart';

enum CourtChartMode {
  heatmap,
  scatter,
}

/// 移动端交互式球场位置可视化组件（支持双指缩放平移、KDE 热力图与散点分布图无缝切换）。
class CourtPositionChartWidget extends StatelessWidget {
  const CourtPositionChartWidget({
    super.key,
    required this.mode,
    required this.upperPoints,
    required this.lowerPoints,
    required this.title,
    required this.upperLabel,
    required this.lowerLabel,
  });

  final CourtChartMode mode;
  final List<Point2D> upperPoints;
  final List<Point2D> lowerPoints;
  final String title;
  final String upperLabel;
  final String lowerLabel;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            children: [
              Text(
                title,
                style: Theme.of(context)
                    .textTheme
                    .titleSmall
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              _LegendDot(color: AppColors.upperPlayerRed, label: upperLabel),
              const SizedBox(width: 12),
              _LegendDot(color: AppColors.lowerPlayerBlue, label: lowerLabel),
            ],
          ),
        ),
        Expanded(
          child: InteractiveViewer(
            minScale: 0.9,
            maxScale: 4.0,
            child: Center(
              child: AspectRatio(
                aspectRatio:
                    CourtConstants.courtWidth / CourtConstants.courtLength,
                child: Container(
                  margin: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1A1A1A),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.darkBorder),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: CustomPaint(
                      painter: _CourtPositionChartPainter(
                        mode: mode,
                        upperPoints: upperPoints,
                        lowerPoints: lowerPoints,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(label, style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }
}

class _CourtPositionChartPainter extends CustomPainter {
  _CourtPositionChartPainter({
    required this.mode,
    required this.upperPoints,
    required this.lowerPoints,
  });

  final CourtChartMode mode;
  final List<Point2D> upperPoints;
  final List<Point2D> lowerPoints;

  @override
  void paint(Canvas canvas, Size size) {
    final pad = 16.0;
    final rect = Rect.fromLTWH(
      pad,
      pad,
      size.width - pad * 2,
      size.height - pad * 2,
    );

    if (mode == CourtChartMode.heatmap) {
      _paintHeatmap(canvas, rect);
    } else {
      _paintScatter(canvas, rect);
    }
    _paintCourtLines(canvas, rect);
  }

  void _paintHeatmap(Canvas canvas, Rect rect) {
    final upperGrid = KdeHeatmapEngine.computeGrid(upperPoints, gridX: 36, gridY: 72);
    final lowerGrid = KdeHeatmapEngine.computeGrid(lowerPoints, gridX: 36, gridY: 72);

    final cellW = rect.width / upperGrid.gridX;
    final cellH = rect.height / upperGrid.gridY;

    for (var gy = 0; gy < upperGrid.gridY; gy++) {
      for (var gx = 0; gx < upperGrid.gridX; gx++) {
        final u = upperGrid.at(gx, gy);
        final l = lowerGrid.at(gx, gy);
        final cellRect = Rect.fromLTWH(
          rect.left + gx * cellW,
          rect.top + gy * cellH,
          cellW + 0.6,
          cellH + 0.6,
        );
        if (u > 0.04) {
          final quantized = (u * 12).floor() / 12.0;
          canvas.drawRect(
            cellRect,
            Paint()
              ..color = AppColors.upperPlayerRed
                  .withValues(alpha: (quantized * 0.85).clamp(0.0, 0.9)),
          );
        }
        if (l > 0.04) {
          final quantized = (l * 12).floor() / 12.0;
          canvas.drawRect(
            cellRect,
            Paint()
              ..color = AppColors.lowerPlayerBlue
                  .withValues(alpha: (quantized * 0.85).clamp(0.0, 0.9)),
          );
        }
      }
    }
  }

  void _paintScatter(Canvas canvas, Rect rect) {
    final upperPaint = Paint()
      ..color = AppColors.upperPlayerRed.withValues(alpha: 0.78);
    final lowerPaint = Paint()
      ..color = AppColors.lowerPlayerBlue.withValues(alpha: 0.78);

    Offset mapPoint(Point2D p) => Offset(
          rect.left + (p.x / CourtConstants.courtWidth) * rect.width,
          rect.top + (p.y / CourtConstants.courtLength) * rect.height,
        );

    for (final p in upperPoints) {
      if (p.x < 0 ||
          p.x > CourtConstants.courtWidth ||
          p.y < 0 ||
          p.y > CourtConstants.courtLength) {
        continue;
      }
      canvas.drawCircle(mapPoint(p), 3.6, upperPaint);
    }

    for (final p in lowerPoints) {
      if (p.x < 0 ||
          p.x > CourtConstants.courtWidth ||
          p.y < 0 ||
          p.y > CourtConstants.courtLength) {
        continue;
      }
      final c = mapPoint(p);
      final tri = Path()
        ..moveTo(c.dx, c.dy - 4.2)
        ..lineTo(c.dx + 4.0, c.dy + 3.6)
        ..lineTo(c.dx - 4.0, c.dy + 3.6)
        ..close();
      canvas.drawPath(tri, lowerPaint);
    }
  }

  void _paintCourtLines(Canvas canvas, Rect rect) {
    final paint = Paint()
      ..color = const Color(0xFFBBBBBB)
      ..strokeWidth = 1.8
      ..style = PaintingStyle.stroke;

    double mx(double m) => rect.left + (m / CourtConstants.courtWidth) * rect.width;
    double my(double m) => rect.top + (m / CourtConstants.courtLength) * rect.height;

    const w = CourtConstants.courtWidth;
    const l = CourtConstants.courtLength;
    const sm = CourtConstants.singlesMargin;
    const bs = CourtConstants.backServiceOffset;
    const sTop = CourtConstants.netY - CourtConstants.serviceLineFromNet;
    const sBot = CourtConstants.netY + CourtConstants.serviceLineFromNet;

    canvas.drawRect(rect, paint);
    canvas.drawLine(Offset(mx(sm), my(0)), Offset(mx(sm), my(l)), paint);
    canvas.drawLine(Offset(mx(w - sm), my(0)), Offset(mx(w - sm), my(l)), paint);
    canvas.drawLine(Offset(mx(0), my(bs)), Offset(mx(w), my(bs)), paint);
    canvas.drawLine(Offset(mx(0), my(l - bs)), Offset(mx(w), my(l - bs)), paint);
    canvas.drawLine(Offset(mx(0), my(sTop)), Offset(mx(w), my(sTop)), paint);
    canvas.drawLine(Offset(mx(0), my(sBot)), Offset(mx(w), my(sBot)), paint);
    canvas.drawLine(Offset(mx(w / 2), my(0)), Offset(mx(w / 2), my(sTop)), paint);
    canvas.drawLine(Offset(mx(w / 2), my(sBot)), Offset(mx(w / 2), my(l)), paint);

    // 球网虚线
    final netY = my(CourtConstants.netY);
    for (var x = rect.left; x < rect.right; x += 12) {
      canvas.drawLine(
        Offset(x, netY),
        Offset((x + 6).clamp(rect.left, rect.right), netY),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _CourtPositionChartPainter oldDelegate) =>
      oldDelegate.mode != mode ||
      oldDelegate.upperPoints != upperPoints ||
      oldDelegate.lowerPoints != lowerPoints;
}
