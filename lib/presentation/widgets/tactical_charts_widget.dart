import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/constants/court_constants.dart';
import '../../core/i18n/app_strings.dart';
import '../../core/theme/app_theme.dart';
import '../../data/visualization/kde_heatmap_engine.dart';
import '../../domain/models/point2d.dart';
import '../../domain/models/shot_analytics.dart';

/// v1.02 新增的三类技战术统计图模式。
enum TacticalChartType {
  shuttleLandingTrajectory,
  hitPoints,
  playerHitPositions,
}

/// v1.02 + v1.03 交互式技战术统计图组件（支持双指缩放、回合过滤、九宫格落点占比热格叠加、图例与核心指标摘要）。
class TacticalCourtChartWidget extends StatefulWidget {
  const TacticalCourtChartWidget({
    super.key,
    required this.type,
    required this.analytics,
    required this.strings,
    this.initialShowNineGrid = true,
  });

  final TacticalChartType type;
  final ShotAnalyticsSummary analytics;
  final AppStrings strings;
  final bool initialShowNineGrid;

  @override
  State<TacticalCourtChartWidget> createState() =>
      _TacticalCourtChartWidgetState();
}

class _TacticalCourtChartWidgetState extends State<TacticalCourtChartWidget> {
  late bool _showNineGrid;

  @override
  void initState() {
    super.initState();
    _showNineGrid = widget.initialShowNineGrid;
  }

  TacticalChartType get type => widget.type;
  ShotAnalyticsSummary get analytics => widget.analytics;
  AppStrings get strings => widget.strings;

  @override
  Widget build(BuildContext context) {
    final title = switch (type) {
      TacticalChartType.shuttleLandingTrajectory =>
        strings.t('shuttle_landing_title'),
      TacticalChartType.hitPoints => strings.t('hit_points_title'),
      TacticalChartType.playerHitPositions =>
        strings.t('hit_player_pos_title'),
    };

    final hasData = switch (type) {
      TacticalChartType.shuttleLandingTrajectory =>
        analytics.trajectories.isNotEmpty || analytics.landingPoints.isNotEmpty,
      TacticalChartType.hitPoints => analytics.hitEvents.isNotEmpty,
      TacticalChartType.playerHitPositions => analytics.hitEvents.any(
          (e) => e.upperPlayerCourt != null || e.lowerPlayerCourt != null,
        ),
    };

    // 落点轨迹图在球场四周保留 0.85m 界外缓冲带，清晰展示界外落点
    final outMarginM =
        type == TacticalChartType.shuttleLandingTrajectory ? 0.85 : 0.35;
    final aspect = (CourtConstants.courtWidth + outMarginM * 2) /
        (CourtConstants.courtLength + outMarginM * 2);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context)
                      .textTheme
                      .titleSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (type == TacticalChartType.shuttleLandingTrajectory) ...[
                FilterChip(
                  label: Text(
                    strings.t('toggle_nine_grid'),
                    style: const TextStyle(fontSize: 11),
                  ),
                  selected: _showNineGrid,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onSelected: (v) => setState(() => _showNineGrid = v),
                ),
                const SizedBox(width: 6),
              ],
              ..._buildLegend(context),
            ],
          ),
        ),
        _buildSummaryChips(context),
        Expanded(
          child: hasData
              ? InteractiveViewer(
                  minScale: 0.9,
                  maxScale: 4.5,
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: aspect,
                      child: Container(
                        margin: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1A1A1A),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: AppColors.darkBorder),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(14),
                          child: CustomPaint(
                            painter: _TacticalCourtPainter(
                              type: type,
                              analytics: analytics,
                              outMarginM: outMarginM,
                              showNineGrid: _showNineGrid,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                )
              : Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      strings.t('tactical_no_data'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white60),
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  List<Widget> _buildLegend(BuildContext context) {
    switch (type) {
      case TacticalChartType.shuttleLandingTrajectory:
        return [
          _LegendItem(
            color: const Color(0xFF00E676),
            label: strings.t('legend_in_court'),
          ),
          const SizedBox(width: 10),
          _LegendItem(
            color: const Color(0xFFFF5252),
            label: strings.t('legend_out_court'),
          ),
          const SizedBox(width: 10),
          _LegendItem(
            color: const Color(0xFFFFC107),
            label: strings.t('legend_return_spot'),
          ),
        ];
      case TacticalChartType.hitPoints:
        return [
          _LegendItem(
            color: AppColors.upperPlayerRed,
            label: strings.t('upper_player'),
          ),
          const SizedBox(width: 10),
          _LegendItem(
            color: AppColors.lowerPlayerBlue,
            label: strings.t('lower_player'),
          ),
        ];
      case TacticalChartType.playerHitPositions:
        return [
          _LegendItem(
            color: AppColors.upperPlayerRed,
            label: strings.t('legend_hitter_filled'),
            filled: true,
          ),
          const SizedBox(width: 10),
          _LegendItem(
            color: AppColors.lowerPlayerBlue,
            label: strings.t('legend_receiver_ring'),
            filled: false,
          ),
        ];
    }
  }

  Widget _buildSummaryChips(BuildContext context) {
    final chips = <Widget>[];
    switch (type) {
      case TacticalChartType.shuttleLandingTrajectory:
        final inPct = (analytics.inCourtRatio * 100).toStringAsFixed(0);
        final spreadPct =
            (analytics.overallLandingZones.spreadEntropy * 100).toStringAsFixed(0);
        chips.addAll([
          _KpiBadge(
            label: strings.t('kpi_trajectories'),
            value: '${analytics.trajectories.length}',
          ),
          _KpiBadge(
            label: strings.t('legend_in_court'),
            value: '${analytics.inCourtLandingCount} ($inPct%)',
            accent: const Color(0xFF00E676),
          ),
          _KpiBadge(
            label: strings.t('kpi_spread_entropy'),
            value: '$spreadPct%',
            accent: const Color(0xFFFFC107),
          ),
        ]);
        break;
      case TacticalChartType.hitPoints:
        chips.addAll([
          _KpiBadge(
            label: strings.t('kpi_total_hits'),
            value: '${analytics.totalHits}',
          ),
          _KpiBadge(
            label: strings.t('upper_player'),
            value: '${analytics.upperHitCount}',
            accent: AppColors.upperPlayerRed,
          ),
          _KpiBadge(
            label: strings.t('lower_player'),
            value: '${analytics.lowerHitCount}',
            accent: AppColors.lowerPlayerBlue,
          ),
        ]);
        break;
      case TacticalChartType.playerHitPositions:
        final uCount = analytics.hitEvents
            .where((e) => e.upperPlayerCourt != null)
            .length;
        final lCount = analytics.hitEvents
            .where((e) => e.lowerPlayerCourt != null)
            .length;
        chips.addAll([
          _KpiBadge(
            label: strings.t('kpi_hit_samples'),
            value: '${analytics.totalHits}',
          ),
          _KpiBadge(
            label: strings.t('upper_player'),
            value: '$uCount',
            accent: AppColors.upperPlayerRed,
          ),
          _KpiBadge(
            label: strings.t('lower_player'),
            value: '$lCount',
            accent: AppColors.lowerPlayerBlue,
          ),
        ]);
        break;
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: chips,
      ),
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({
    required this.color,
    required this.label,
    this.filled = true,
  });

  final Color color;
  final String label;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(
            color: filled ? color : Colors.transparent,
            border: Border.all(color: color, width: 1.8),
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 11),
        ),
      ],
    );
  }
}

class _KpiBadge extends StatelessWidget {
  const _KpiBadge({
    required this.label,
    required this.value,
    this.accent,
  });

  final String label;
  final String value;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: (accent ?? AppColors.courtGreen).withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$label: ',
            style: const TextStyle(fontSize: 11, color: Colors.white70),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: accent ?? Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

class _TacticalCourtPainter extends CustomPainter {
  _TacticalCourtPainter({
    required this.type,
    required this.analytics,
    required this.outMarginM,
    this.showNineGrid = false,
  });

  final TacticalChartType type;
  final ShotAnalyticsSummary analytics;
  final double outMarginM;
  final bool showNineGrid;

  @override
  void paint(Canvas canvas, Size size) {
    const padPx = 12.0;
    final plotRect = Rect.fromLTWH(
      padPx,
      padPx,
      size.width - padPx * 2,
      size.height - padPx * 2,
    );

    final totalW = CourtConstants.courtWidth + outMarginM * 2;
    final totalL = CourtConstants.courtLength + outMarginM * 2;

    double mx(double meterX) =>
        plotRect.left + ((meterX + outMarginM) / totalW) * plotRect.width;
    double my(double meterY) =>
        plotRect.top + ((meterY + outMarginM) / totalL) * plotRect.height;
    Offset mapPt(Point2D pt) => Offset(mx(pt.x), my(pt.y));

    final courtRect = Rect.fromLTRB(
      mx(0),
      my(0),
      mx(CourtConstants.courtWidth),
      my(CourtConstants.courtLength),
    );

    // 淡绿色球场底纹，凸显界内/界外边界
    canvas.drawRect(
      courtRect,
      Paint()..color = const Color(0xFF0E3B2B).withValues(alpha: 0.45),
    );

    // 先绘制热力底图（击球点图）或九宫格占比热格（落点轨迹图）
    if (type == TacticalChartType.hitPoints && analytics.hitEvents.isNotEmpty) {
      _paintHitHeatmapBackdrop(canvas, courtRect);
    } else if (type == TacticalChartType.shuttleLandingTrajectory &&
        showNineGrid) {
      _paintNineGridOverlay(canvas, mx, my);
    }

    // 标准羽毛球场线条
    _paintCourtLines(canvas, courtRect, mx, my);

    // 前景技战术数据层
    switch (type) {
      case TacticalChartType.shuttleLandingTrajectory:
        _paintShuttleLandingAndTrajectories(canvas, mapPt);
        break;
      case TacticalChartType.hitPoints:
        _paintHitPoints(canvas, mapPt);
        break;
      case TacticalChartType.playerHitPositions:
        _paintPlayerPositionsAtHit(canvas, mapPt);
        break;
    }
  }

  void _paintNineGridOverlay(
    Canvas canvas,
    double Function(double) mx,
    double Function(double) my,
  ) {
    const w = CourtConstants.courtWidth;
    const netY = CourtConstants.netY;
    const colBounds = [0.0, w / 3.0, w * 2.0 / 3.0, w];
    const depthBounds = [0.0, 2.20, 4.60, 6.70];

    void paintHalf(LandingZoneStats stats, bool isUpperHalf, Color baseColor) {
      final borderPaint = Paint()
        ..color = Colors.white.withValues(alpha: 0.22)
        ..strokeWidth = 1.0
        ..style = PaintingStyle.stroke;

      for (var row = 0; row < 3; row++) {
        final d1 = depthBounds[row];
        final d2 = depthBounds[row + 1];
        final yA = isUpperHalf ? netY - d2 : netY + d1;
        final yB = isUpperHalf ? netY - d1 : netY + d2;
        for (var col = 0; col < 3; col++) {
          final rect = Rect.fromLTRB(
            mx(colBounds[col]),
            my(yA),
            mx(colBounds[col + 1]),
            my(yB),
          );
          final ratio = stats.ratioAt(row, col);
          final count = stats.countAt(row, col);
          if (ratio > 0) {
            final alpha = (0.14 + ratio * 0.62).clamp(0.14, 0.72);
            canvas.drawRect(
              rect,
              Paint()..color = baseColor.withValues(alpha: alpha),
            );
          }
          canvas.drawRect(rect, borderPaint);

          if (count > 0 && rect.width >= 26 && rect.height >= 20) {
            final pct = '${(ratio * 100).round()}%';
            final tp = TextPainter(
              text: TextSpan(
                text: '$pct\n($count)',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.92),
                  fontSize: (rect.width * 0.20).clamp(8.5, 12.0),
                  fontWeight: FontWeight.bold,
                  height: 1.15,
                  shadows: const [
                    Shadow(color: Colors.black87, blurRadius: 3),
                  ],
                ),
              ),
              textAlign: TextAlign.center,
              textDirection: TextDirection.ltr,
            )..layout(maxWidth: rect.width - 2);
            tp.paint(
              canvas,
              Offset(
                rect.center.dx - tp.width / 2,
                rect.center.dy - tp.height / 2,
              ),
            );
          }
        }
      }
    }

    // 上半场落点多为下场球员进攻所致（青蓝热格），下半场落点多为上场球员进攻所致（暖红热格）
    paintHalf(analytics.upperHalfLandingZones, true, AppColors.lowerPlayerBlue);
    paintHalf(analytics.lowerHalfLandingZones, false, AppColors.upperPlayerRed);
  }

  void _paintHitHeatmapBackdrop(Canvas canvas, Rect courtRect) {
    final upperHits = analytics.hitEvents
        .where((e) => e.hitter == PlayerSide.upper)
        .map((e) => e.hitCourtPosition)
        .toList(growable: false);
    final lowerHits = analytics.hitEvents
        .where((e) => e.hitter == PlayerSide.lower)
        .map((e) => e.hitCourtPosition)
        .toList(growable: false);

    final uGrid = KdeHeatmapEngine.computeGrid(upperHits, gridX: 28, gridY: 56);
    final lGrid = KdeHeatmapEngine.computeGrid(lowerHits, gridX: 28, gridY: 56);
    final cellW = courtRect.width / uGrid.gridX;
    final cellH = courtRect.height / uGrid.gridY;

    for (var gy = 0; gy < uGrid.gridY; gy++) {
      for (var gx = 0; gx < uGrid.gridX; gx++) {
        final u = uGrid.at(gx, gy);
        final l = lGrid.at(gx, gy);
        if (u < 0.08 && l < 0.08) continue;
        final cell = Rect.fromLTWH(
          courtRect.left + gx * cellW,
          courtRect.top + gy * cellH,
          cellW + 0.6,
          cellH + 0.6,
        );
        if (u >= 0.08) {
          canvas.drawRect(
            cell,
            Paint()
              ..color = AppColors.upperPlayerRed
                  .withValues(alpha: (u * 0.42).clamp(0.0, 0.45)),
          );
        }
        if (l >= 0.08) {
          canvas.drawRect(
            cell,
            Paint()
              ..color = AppColors.lowerPlayerBlue
                  .withValues(alpha: (l * 0.42).clamp(0.0, 0.45)),
          );
        }
      }
    }
  }

  void _paintShuttleLandingAndTrajectories(
    Canvas canvas,
    Offset Function(Point2D) mapPt,
  ) {
    // 1. 绘制逐拍飞行轨迹线与方向箭头
    for (final seg in analytics.trajectories) {
      if (seg.courtPoints.length < 2) continue;
      final lineColor = switch (seg.hitter) {
        PlayerSide.upper => const Color(0xFFFF8A65).withValues(alpha: 0.68),
        PlayerSide.lower => const Color(0xFF4FC3F7).withValues(alpha: 0.68),
        null => const Color(0xFFFFD54F).withValues(alpha: 0.62),
      };
      final path = Path();
      final p0 = mapPt(seg.courtPoints.first);
      path.moveTo(p0.dx, p0.dy);
      for (var i = 1; i < seg.courtPoints.length; i++) {
        final p = mapPt(seg.courtPoints[i]);
        path.lineTo(p.dx, p.dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = lineColor
          ..strokeWidth = seg.isTerminal ? 2.2 : 1.5
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );

      // 在终点附近绘制小型方向箭头
      final tailPrev = mapPt(seg.courtPoints[seg.courtPoints.length - 2]);
      final tailEnd = mapPt(seg.courtPoints.last);
      _drawArrowHead(canvas, tailPrev, tailEnd, lineColor);
    }

    // 2. 绘制落点标记（界内触地绿圈靶心 / 界外触地红叉 / 回合中接击点琥珀菱形）
    for (final lp in analytics.landingPoints) {
      final c = mapPt(lp.courtPosition);
      if (lp.isTerminalLanding) {
        if (lp.inDoublesCourt) {
          canvas.drawCircle(
            c,
            6.5,
            Paint()..color = const Color(0xFF00E676).withValues(alpha: 0.28),
          );
          canvas.drawCircle(
            c,
            4.2,
            Paint()..color = const Color(0xFF00E676),
          );
          canvas.drawCircle(
            c,
            4.2,
            Paint()
              ..color = Colors.white
              ..strokeWidth = 1.2
              ..style = PaintingStyle.stroke,
          );
        } else {
          final xPaint = Paint()
            ..color = const Color(0xFFFF5252)
            ..strokeWidth = 2.4
            ..strokeCap = StrokeCap.round;
          canvas.drawLine(Offset(c.dx - 5, c.dy - 5), Offset(c.dx + 5, c.dy + 5), xPaint);
          canvas.drawLine(Offset(c.dx + 5, c.dy - 5), Offset(c.dx - 5, c.dy + 5), xPaint);
        }
      } else {
        final diamond = Path()
          ..moveTo(c.dx, c.dy - 4.5)
          ..lineTo(c.dx + 4.5, c.dy)
          ..lineTo(c.dx, c.dy + 4.5)
          ..lineTo(c.dx - 4.5, c.dy)
          ..close();
        canvas.drawPath(
          diamond,
          Paint()..color = const Color(0xFFFFC107).withValues(alpha: 0.85),
        );
        canvas.drawPath(
          diamond,
          Paint()
            ..color = Colors.black87
            ..strokeWidth = 1.0
            ..style = PaintingStyle.stroke,
        );
      }
    }
  }

  void _paintHitPoints(
    Canvas canvas,
    Offset Function(Point2D) mapPt,
  ) {
    for (final hit in analytics.hitEvents) {
      final c = mapPt(hit.hitCourtPosition);
      final isUpper = hit.hitter == PlayerSide.upper;
      final baseColor =
          isUpper ? AppColors.upperPlayerRed : AppColors.lowerPlayerBlue;
      // 依据出球速度微调标记半径（4.2..7.5 px）
      final radius =
          (4.2 + (hit.outboundSpeedPxPerSec / 650.0).clamp(0.0, 3.2));

      canvas.drawCircle(
        c,
        radius + 2.5,
        Paint()..color = baseColor.withValues(alpha: 0.25),
      );
      if (isUpper) {
        canvas.drawCircle(c, radius, Paint()..color = baseColor);
        canvas.drawCircle(
          c,
          radius,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.85)
            ..strokeWidth = 1.1
            ..style = PaintingStyle.stroke,
        );
      } else {
        final tri = Path()
          ..moveTo(c.dx, c.dy - radius * 1.15)
          ..lineTo(c.dx + radius * 1.05, c.dy + radius * 0.9)
          ..lineTo(c.dx - radius * 1.05, c.dy + radius * 0.9)
          ..close();
        canvas.drawPath(tri, Paint()..color = baseColor);
        canvas.drawPath(
          tri,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.85)
            ..strokeWidth = 1.1
            ..style = PaintingStyle.stroke,
        );
      }
    }
  }

  void _paintPlayerPositionsAtHit(
    Canvas canvas,
    Offset Function(Point2D) mapPt,
  ) {
    final upperPts = <Point2D>[];
    final lowerPts = <Point2D>[];

    for (final hit in analytics.hitEvents) {
      final u = hit.upperPlayerCourt;
      final l = hit.lowerPlayerCourt;

      if (u != null) {
        upperPts.add(u);
        final c = mapPt(u);
        final isHitter = hit.hitter == PlayerSide.upper;
        if (isHitter) {
          canvas.drawCircle(
            c,
            5.2,
            Paint()..color = AppColors.upperPlayerRed.withValues(alpha: 0.9),
          );
          canvas.drawCircle(
            c,
            5.2,
            Paint()
              ..color = Colors.white
              ..strokeWidth = 1.2
              ..style = PaintingStyle.stroke,
          );
        } else {
          canvas.drawCircle(
            c,
            4.8,
            Paint()
              ..color = AppColors.upperPlayerRed.withValues(alpha: 0.78)
              ..strokeWidth = 1.8
              ..style = PaintingStyle.stroke,
          );
        }
      }

      if (l != null) {
        lowerPts.add(l);
        final c = mapPt(l);
        final isHitter = hit.hitter == PlayerSide.lower;
        final tri = Path()
          ..moveTo(c.dx, c.dy - 5.6)
          ..lineTo(c.dx + 5.2, c.dy + 4.6)
          ..lineTo(c.dx - 5.2, c.dy + 4.6)
          ..close();
        if (isHitter) {
          canvas.drawPath(
            tri,
            Paint()..color = AppColors.lowerPlayerBlue.withValues(alpha: 0.9),
          );
          canvas.drawPath(
            tri,
            Paint()
              ..color = Colors.white
              ..strokeWidth = 1.2
              ..style = PaintingStyle.stroke,
          );
        } else {
          canvas.drawPath(
            tri,
            Paint()
              ..color = AppColors.lowerPlayerBlue.withValues(alpha: 0.78)
              ..strokeWidth = 1.8
              ..style = PaintingStyle.stroke,
          );
        }
      }
    }

    // 绘制双方击球瞬间平均重心十字靶标（回位参考点）
    _drawMeanCrosshair(canvas, upperPts, mapPt, AppColors.upperPlayerRed);
    _drawMeanCrosshair(canvas, lowerPts, mapPt, AppColors.lowerPlayerBlue);
  }

  void _drawMeanCrosshair(
    Canvas canvas,
    List<Point2D> pts,
    Offset Function(Point2D) mapPt,
    Color color,
  ) {
    if (pts.length < 2) return;
    var sx = 0.0;
    var sy = 0.0;
    for (final p in pts) {
      sx += p.x;
      sy += p.y;
    }
    final mean = mapPt(Point2D(sx / pts.length, sy / pts.length));
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.92)
      ..strokeWidth = 2.0;
    canvas.drawCircle(
      mean,
      9.0,
      Paint()
        ..color = color.withValues(alpha: 0.25)
        ..style = PaintingStyle.fill,
    );
    canvas.drawCircle(
      mean,
      9.0,
      Paint()
        ..color = color
        ..strokeWidth = 1.8
        ..style = PaintingStyle.stroke,
    );
    canvas.drawLine(Offset(mean.dx - 6, mean.dy), Offset(mean.dx + 6, mean.dy), paint);
    canvas.drawLine(Offset(mean.dx, mean.dy - 6), Offset(mean.dx, mean.dy + 6), paint);
  }

  void _drawArrowHead(Canvas canvas, Offset from, Offset to, Color color) {
    final dx = to.dx - from.dx;
    final dy = to.dy - from.dy;
    final len = math.sqrt(dx * dx + dy * dy);
    if (len < 4.0) return;
    final ux = dx / len;
    final uy = dy / len;
    const arrowLen = 7.0;
    const arrowW = 3.5;
    final left = Offset(
      to.dx - ux * arrowLen - uy * arrowW,
      to.dy - uy * arrowLen + ux * arrowW,
    );
    final right = Offset(
      to.dx - ux * arrowLen + uy * arrowW,
      to.dy - uy * arrowLen - ux * arrowW,
    );
    final path = Path()
      ..moveTo(to.dx, to.dy)
      ..lineTo(left.dx, left.dy)
      ..lineTo(right.dx, right.dy)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  void _paintCourtLines(
    Canvas canvas,
    Rect courtRect,
    double Function(double) mx,
    double Function(double) my,
  ) {
    final paint = Paint()
      ..color = const Color(0xFFCCCCCC)
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;

    const w = CourtConstants.courtWidth;
    const l = CourtConstants.courtLength;
    const sm = CourtConstants.singlesMargin;
    const bs = CourtConstants.backServiceOffset;
    const sTop = CourtConstants.netY - CourtConstants.serviceLineFromNet;
    const sBot = CourtConstants.netY + CourtConstants.serviceLineFromNet;

    canvas.drawRect(courtRect, paint);
    canvas.drawLine(Offset(mx(sm), my(0)), Offset(mx(sm), my(l)), paint);
    canvas.drawLine(Offset(mx(w - sm), my(0)), Offset(mx(w - sm), my(l)), paint);
    canvas.drawLine(Offset(mx(0), my(bs)), Offset(mx(w), my(bs)), paint);
    canvas.drawLine(Offset(mx(0), my(l - bs)), Offset(mx(w), my(l - bs)), paint);
    canvas.drawLine(Offset(mx(0), my(sTop)), Offset(mx(w), my(sTop)), paint);
    canvas.drawLine(Offset(mx(0), my(sBot)), Offset(mx(w), my(sBot)), paint);
    canvas.drawLine(Offset(mx(w / 2), my(0)), Offset(mx(w / 2), my(sTop)), paint);
    canvas.drawLine(Offset(mx(w / 2), my(sBot)), Offset(mx(w / 2), my(l)), paint);

    final netY = my(CourtConstants.netY);
    for (var x = courtRect.left; x < courtRect.right; x += 12) {
      canvas.drawLine(
        Offset(x, netY),
        Offset((x + 6).clamp(courtRect.left, courtRect.right), netY),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _TacticalCourtPainter oldDelegate) =>
      oldDelegate.type != type ||
      oldDelegate.analytics != analytics ||
      oldDelegate.outMarginM != outMarginM ||
      oldDelegate.showNineGrid != showNineGrid;
}
