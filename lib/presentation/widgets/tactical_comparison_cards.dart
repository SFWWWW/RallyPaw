import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/i18n/app_strings.dart';
import '../../core/theme/app_theme.dart';
import '../../domain/models/shot_analytics.dart';

/// v1.03 数据统计页的四大技战术对比看板：
/// 1. 平均击球移动距离对比卡
/// 2. 移动击球效率对比卡（0–100 总分 + 调动杠杆比 / 步法直达率 / 到位击球质量）
/// 3. 球种分类（8类含发小球/发后场）与发球 1~5 号区分布对比卡
/// 4. 双半场九宫格落点占比明细与出界方向统计卡
class TacticalComparisonDashboard extends StatelessWidget {
  const TacticalComparisonDashboard({
    super.key,
    required this.analytics,
    required this.strings,
  });

  final ShotAnalyticsSummary analytics;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _MovementDistanceComparisonCard(
          upper: analytics.upperMetrics,
          lower: analytics.lowerMetrics,
          strings: strings,
        ),
        const SizedBox(height: 12),
        _MovementEfficiencyComparisonCard(
          upper: analytics.upperMetrics,
          lower: analytics.lowerMetrics,
          strings: strings,
        ),
        const SizedBox(height: 12),
        _ShotTypeAndServeZoneCard(
          upper: analytics.upperMetrics,
          lower: analytics.lowerMetrics,
          strings: strings,
        ),
        const SizedBox(height: 12),
        _NineGridDistributionCard(
          upperHalf: analytics.upperHalfLandingZones,
          lowerHalf: analytics.lowerHalfLandingZones,
          overall: analytics.overallLandingZones,
          strings: strings,
        ),
      ],
    );
  }
}

class _MovementDistanceComparisonCard extends StatelessWidget {
  const _MovementDistanceComparisonCard({
    required this.upper,
    required this.lower,
    required this.strings,
  });

  final PlayerTacticalMetrics upper;
  final PlayerTacticalMetrics lower;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final unit = strings.t('unit_m_per_shot');
    final unitM = strings.t('unit_distance');
    final maxPath = math.max(
      1.0,
      math.max(upper.avgPathDistancePerShot, lower.avgPathDistancePerShot),
    );
    final maxReact = math.max(
      1.0,
      math.max(
        upper.avgReactDisplacementPerShot,
        lower.avgReactDisplacementPerShot,
      ),
    );
    final diff = (upper.avgPathDistancePerShot - lower.avgPathDistancePerShot);
    final hasShots = upper.shotCount > 0 || lower.shotCount > 0;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CardHeader(
              icon: Icons.directions_run_rounded,
              title: strings.t('v103_avg_dist_title'),
            ),
            const SizedBox(height: 12),
            if (!hasShots)
              Text(
                strings.t('tactical_no_data'),
                style: const TextStyle(color: Colors.white60, fontSize: 12),
              )
            else ...[
              _DualMetricBar(
                label: strings.t('v103_path_per_shot'),
                upperValue: upper.avgPathDistancePerShot,
                lowerValue: lower.avgPathDistancePerShot,
                maxScale: maxPath,
                upperText:
                    '${upper.avgPathDistancePerShot.toStringAsFixed(2)} $unit',
                lowerText:
                    '${lower.avgPathDistancePerShot.toStringAsFixed(2)} $unit',
                upperLabel: strings.t('upper_player'),
                lowerLabel: strings.t('lower_player'),
              ),
              const SizedBox(height: 12),
              _DualMetricBar(
                label: strings.t('v103_react_disp_per_shot'),
                upperValue: upper.avgReactDisplacementPerShot,
                lowerValue: lower.avgReactDisplacementPerShot,
                maxScale: maxReact,
                upperText:
                    '${upper.avgReactDisplacementPerShot.toStringAsFixed(2)} $unit',
                lowerText:
                    '${lower.avgReactDisplacementPerShot.toStringAsFixed(2)} $unit',
                upperLabel: strings.t('upper_player'),
                lowerLabel: strings.t('lower_player'),
              ),
              const Divider(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '${strings.t('v103_max_single_shot')}: '
                    '${strings.t('upper_player')} ${upper.maxSingleShotDistance.toStringAsFixed(2)}$unitM · '
                    '${strings.t('lower_player')} ${lower.maxSingleShotDistance.toStringAsFixed(2)}$unitM',
                    style: const TextStyle(fontSize: 11.5, color: Colors.white70),
                  ),
                ],
              ),
              if (upper.shotCount > 0 && lower.shotCount > 0) ...[
                const SizedBox(height: 6),
                Text(
                  diff.abs() < 0.05
                      ? strings.t('v103_dist_even')
                      : '${diff > 0 ? strings.t('lower_player') : strings.t('upper_player')} '
                          '${strings.t('v103_dist_saves')} ${diff.abs().toStringAsFixed(2)} $unit',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.courtGreen,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _MovementEfficiencyComparisonCard extends StatelessWidget {
  const _MovementEfficiencyComparisonCard({
    required this.upper,
    required this.lower,
    required this.strings,
  });

  final PlayerTacticalMetrics upper;
  final PlayerTacticalMetrics lower;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final hasShots = upper.shotCount > 0 || lower.shotCount > 0;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CardHeader(
              icon: Icons.speed_rounded,
              title: strings.t('v103_efficiency_title'),
            ),
            const SizedBox(height: 12),
            if (!hasShots)
              Text(
                strings.t('tactical_no_data'),
                style: const TextStyle(color: Colors.white60, fontSize: 12),
              )
            else ...[
              Row(
                children: [
                  Expanded(
                    child: _ScoreTile(
                      label: strings.t('upper_player'),
                      score: upper.efficiencyScore,
                      color: AppColors.upperPlayerRed,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _ScoreTile(
                      label: strings.t('lower_player'),
                      score: lower.efficiencyScore,
                      color: AppColors.lowerPlayerBlue,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              _DualMetricBar(
                label: strings.t('v103_eff_leverage'),
                upperValue: upper.displacementLeverage,
                lowerValue: lower.displacementLeverage,
                maxScale: math.max(
                  2.0,
                  math.max(upper.displacementLeverage, lower.displacementLeverage),
                ),
                upperText: '${upper.displacementLeverage.toStringAsFixed(2)}x',
                lowerText: '${lower.displacementLeverage.toStringAsFixed(2)}x',
                upperLabel: strings.t('upper_player'),
                lowerLabel: strings.t('lower_player'),
              ),
              const SizedBox(height: 10),
              _DualMetricBar(
                label: strings.t('v103_eff_directness'),
                upperValue: upper.stepDirectness,
                lowerValue: lower.stepDirectness,
                maxScale: 1.0,
                upperText: '${(upper.stepDirectness * 100).round()}%',
                lowerText: '${(lower.stepDirectness * 100).round()}%',
                upperLabel: strings.t('upper_player'),
                lowerLabel: strings.t('lower_player'),
              ),
              const SizedBox(height: 10),
              _DualMetricBar(
                label: strings.t('v103_eff_quality'),
                upperValue: upper.arrivalQuality,
                lowerValue: lower.arrivalQuality,
                maxScale: 1.0,
                upperText: '${(upper.arrivalQuality * 100).round()}%',
                lowerText: '${(lower.arrivalQuality * 100).round()}%',
                upperLabel: strings.t('upper_player'),
                lowerLabel: strings.t('lower_player'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ShotTypeAndServeZoneCard extends StatelessWidget {
  const _ShotTypeAndServeZoneCard({
    required this.upper,
    required this.lower,
    required this.strings,
  });

  final PlayerTacticalMetrics upper;
  final PlayerTacticalMetrics lower;
  final AppStrings strings;

  String _shotLabel(ShotType t) => switch (t) {
        ShotType.serveShort => strings.t('shot_serve_short'),
        ShotType.serveDeep => strings.t('shot_serve_deep'),
        ShotType.clear => strings.t('shot_clear'),
        ShotType.drop => strings.t('shot_drop'),
        ShotType.smash => strings.t('shot_smash'),
        ShotType.drive => strings.t('shot_drive'),
        ShotType.lift => strings.t('shot_lift'),
        ShotType.netShot => strings.t('shot_net'),
      };

  @override
  Widget build(BuildContext context) {
    final total = upper.totalClassifiedShots + lower.totalClassifiedShots;
    var maxCat = 1;
    for (final t in ShotType.values) {
      maxCat = math.max(maxCat, upper.shotTypeCounts[t] ?? 0);
      maxCat = math.max(maxCat, lower.shotTypeCounts[t] ?? 0);
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CardHeader(
              icon: Icons.category_outlined,
              title: strings.t('v103_shot_types_title'),
            ),
            const SizedBox(height: 12),
            if (total == 0)
              Text(
                strings.t('tactical_no_data'),
                style: const TextStyle(color: Colors.white60, fontSize: 12),
              )
            else ...[
              for (final t in ShotType.values)
                if ((upper.shotTypeCounts[t] ?? 0) > 0 ||
                    (lower.shotTypeCounts[t] ?? 0) > 0) ...[
                  _DualMetricBar(
                    label: _shotLabel(t),
                    upperValue: (upper.shotTypeCounts[t] ?? 0).toDouble(),
                    lowerValue: (lower.shotTypeCounts[t] ?? 0).toDouble(),
                    maxScale: maxCat.toDouble(),
                    upperText: '${upper.shotTypeCounts[t] ?? 0}',
                    lowerText: '${lower.shotTypeCounts[t] ?? 0}',
                    upperLabel: strings.t('upper_player'),
                    lowerLabel: strings.t('lower_player'),
                  ),
                  const SizedBox(height: 8),
                ],
              const Divider(height: 20),
              // 直线 vs 斜线比例
              Text(
                '${strings.t('v103_cross_court_ratio')}: '
                '${strings.t('upper_player')} ${(upper.crossCourtRatio * 100).round()}% · '
                '${strings.t('lower_player')} ${(lower.crossCourtRatio * 100).round()}%',
                style: const TextStyle(fontSize: 12, color: Colors.white70),
              ),
              const SizedBox(height: 10),
              // 发球 1~5 号区分布徽章
              Text(
                strings.t('v103_serve_zones_title'),
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (var z = 1; z <= 5; z++)
                    _ServeZoneChip(
                      zone: z,
                      label: strings.t('serve_zone_$z'),
                      upperCount: upper.serveZoneCounts[z] ?? 0,
                      lowerCount: lower.serveZoneCounts[z] ?? 0,
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _NineGridDistributionCard extends StatelessWidget {
  const _NineGridDistributionCard({
    required this.upperHalf,
    required this.lowerHalf,
    required this.overall,
    required this.strings,
  });

  final LandingZoneStats upperHalf;
  final LandingZoneStats lowerHalf;
  final LandingZoneStats overall;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CardHeader(
              icon: Icons.grid_on_rounded,
              title: strings.t('v103_nine_grid_title'),
            ),
            const SizedBox(height: 10),
            if (overall.totalCount == 0)
              Text(
                strings.t('tactical_no_data'),
                style: const TextStyle(color: Colors.white60, fontSize: 12),
              )
            else ...[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _MiniNineGrid(
                      title: strings.t('v103_upper_half_grid'),
                      stats: upperHalf,
                      accent: AppColors.lowerPlayerBlue,
                      rowLabels: [
                        strings.t('zone_back'),
                        strings.t('zone_mid'),
                        strings.t('zone_front'),
                      ],
                      reverseRows: true,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _MiniNineGrid(
                      title: strings.t('v103_lower_half_grid'),
                      stats: lowerHalf,
                      accent: AppColors.upperPlayerRed,
                      rowLabels: [
                        strings.t('zone_front'),
                        strings.t('zone_mid'),
                        strings.t('zone_back'),
                      ],
                      reverseRows: false,
                    ),
                  ),
                ],
              ),
              const Divider(height: 20),
              Text(
                '${strings.t('kpi_spread_entropy')}: ${(overall.spreadEntropy * 100).round()}% · '
                '${strings.t('v103_out_breakdown')}: '
                '${strings.t('v103_out_back')} ${overall.outBackCount} / '
                '${strings.t('v103_out_left')} ${overall.outLeftCount} / '
                '${strings.t('v103_out_right')} ${overall.outRightCount}',
                style: const TextStyle(fontSize: 11.5, color: Colors.white70),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MiniNineGrid extends StatelessWidget {
  const _MiniNineGrid({
    required this.title,
    required this.stats,
    required this.accent,
    required this.rowLabels,
    required this.reverseRows,
  });

  final String title;
  final LandingZoneStats stats;
  final Color accent;
  final List<String> rowLabels;
  final bool reverseRows;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$title (${stats.inCourtCount})',
          style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 6),
        for (var visualRow = 0; visualRow < 3; visualRow++) ...[
          Builder(
            builder: (context) {
              final dataRow = reverseRows ? (2 - visualRow) : visualRow;
              return Row(
                children: [
                  SizedBox(
                    width: 28,
                    child: Text(
                      rowLabels[visualRow],
                      style:
                          const TextStyle(fontSize: 9.5, color: Colors.white54),
                    ),
                  ),
                  for (var col = 0; col < 3; col++)
                    Expanded(
                      child: Container(
                        margin: const EdgeInsets.all(1.5),
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        decoration: BoxDecoration(
                          color: stats.ratioAt(dataRow, col) > 0
                              ? accent.withValues(
                                  alpha: (0.14 + stats.ratioAt(dataRow, col) * 0.65)
                                      .clamp(0.14, 0.78),
                                )
                              : Colors.white.withValues(alpha: 0.04),
                          borderRadius: BorderRadius.circular(5),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.12),
                          ),
                        ),
                        child: Text(
                          '${(stats.ratioAt(dataRow, col) * 100).round()}%',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ],
    );
  }
}

class _CardHeader extends StatelessWidget {
  const _CardHeader({required this.icon, required this.title});
  final IconData icon;
  final String title;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, color: AppColors.courtGreen, size: 18),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
            style: Theme.of(context)
                .textTheme
                .titleMedium
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }
}

class _ScoreTile extends StatelessWidget {
  const _ScoreTile({
    required this.label,
    required this.score,
    required this.color,
  });

  final String label;
  final double score;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Column(
        children: [
          Text(label, style: const TextStyle(fontSize: 12, color: Colors.white70)),
          const SizedBox(height: 4),
          Text(
            score.toStringAsFixed(1),
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _DualMetricBar extends StatelessWidget {
  const _DualMetricBar({
    required this.label,
    required this.upperValue,
    required this.lowerValue,
    required this.maxScale,
    required this.upperText,
    required this.lowerText,
    required this.upperLabel,
    required this.lowerLabel,
  });

  final String label;
  final double upperValue;
  final double lowerValue;
  final double maxScale;
  final String upperText;
  final String lowerText;
  final String upperLabel;
  final String lowerLabel;

  @override
  Widget build(BuildContext context) {
    final safeMax = maxScale <= 0 ? 1.0 : maxScale;
    final uFrac = (upperValue / safeMax).clamp(0.0, 1.0);
    final lFrac = (lowerValue / safeMax).clamp(0.0, 1.0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        _SingleBarRow(
          tag: upperLabel,
          fraction: uFrac,
          valueText: upperText,
          color: AppColors.upperPlayerRed,
        ),
        const SizedBox(height: 3),
        _SingleBarRow(
          tag: lowerLabel,
          fraction: lFrac,
          valueText: lowerText,
          color: AppColors.lowerPlayerBlue,
        ),
      ],
    );
  }
}

class _SingleBarRow extends StatelessWidget {
  const _SingleBarRow({
    required this.tag,
    required this.fraction,
    required this.valueText,
    required this.color,
  });

  final String tag;
  final double fraction;
  final String valueText;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(
          width: 64,
          child: Text(
            tag,
            style: const TextStyle(fontSize: 11, color: Colors.white60),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: fraction,
              minHeight: 7,
              backgroundColor: Colors.white.withValues(alpha: 0.08),
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 72,
          child: Text(
            valueText,
            textAlign: TextAlign.right,
            style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }
}

class _ServeZoneChip extends StatelessWidget {
  const _ServeZoneChip({
    required this.zone,
    required this.label,
    required this.upperCount,
    required this.lowerCount,
  });

  final int zone;
  final String label;
  final int upperCount;
  final int lowerCount;

  @override
  Widget build(BuildContext context) {
    final total = upperCount + lowerCount;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: total > 0
            ? AppColors.courtGreen.withValues(alpha: 0.14)
            : Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: total > 0
              ? AppColors.courtGreen.withValues(alpha: 0.45)
              : Colors.white.withValues(alpha: 0.12),
        ),
      ),
      child: Text(
        '$label: $total (U:$upperCount / L:$lowerCount)',
        style: TextStyle(
          fontSize: 11,
          color: total > 0 ? Colors.white : Colors.white54,
          fontWeight: total > 0 ? FontWeight.w600 : FontWeight.normal,
        ),
      ),
    );
  }
}
