import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/constants/court_constants.dart';
import '../../core/i18n/app_strings.dart';
import '../../core/theme/app_theme.dart';
import '../../domain/models/shot_analytics.dart';

/// v1.03 + v1.04 数据统计页技战术对比看板（紧凑小 Tab 点击展开，避免首屏过长拥挤）：
/// 1. 球速测量对比（默认展开，内置「走势与每拍 / 分球种均速 / Top 5 榜」分段小 Tab）
/// 2. 平均击球移动距离对比（点击展开）
/// 3. 移动击球效率对比（点击展开）
/// 4. 球种分类与发球 1~5 号区分布对比（点击展开）
/// 5. 双半场九宫格落点占比明细（点击展开）
class TacticalComparisonDashboard extends StatefulWidget {
  const TacticalComparisonDashboard({
    super.key,
    required this.analytics,
    required this.strings,
  });

  final ShotAnalyticsSummary analytics;
  final AppStrings strings;

  @override
  State<TacticalComparisonDashboard> createState() =>
      _TacticalComparisonDashboardState();
}

class _TacticalComparisonDashboardState
    extends State<TacticalComparisonDashboard> {
  final Set<String> _expandedSections = {'speed'};

  void _toggle(String key) {
    setState(() {
      if (_expandedSections.contains(key)) {
        _expandedSections.remove(key);
      } else {
        _expandedSections.add(key);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final analytics = widget.analytics;
    final strings = widget.strings;
    final upper = analytics.upperMetrics;
    final lower = analytics.lowerMetrics;

    final speedSummary = (upper.peakLaunchSpeedKmh > 0 ||
            lower.peakLaunchSpeedKmh > 0)
        ? '${upper.peakLaunchSpeedKmh > 0 ? upper.peakLaunchSpeedKmh.round() : '--'} / '
            '${lower.peakLaunchSpeedKmh > 0 ? lower.peakLaunchSpeedKmh.round() : '--'} km/h'
        : strings.t('stats_tap_to_expand');

    final unitPerShot = strings.t('unit_m_per_shot');
    final distSummary = (upper.shotCount > 0 || lower.shotCount > 0)
        ? '${upper.avgPathDistancePerShot.toStringAsFixed(1)} / '
            '${lower.avgPathDistancePerShot.toStringAsFixed(1)} $unitPerShot'
        : strings.t('stats_tap_to_expand');

    final effSummary = (upper.shotCount > 0 || lower.shotCount > 0)
        ? '${upper.efficiencyScore.toStringAsFixed(0)} vs ${lower.efficiencyScore.toStringAsFixed(0)}'
        : strings.t('stats_tap_to_expand');

    final shotSummary =
        '${upper.totalClassifiedShots + lower.totalClassifiedShots} ${strings.t('kpi_total_hits')}';

    final gridSummary = analytics.overallLandingZones.totalCount > 0
        ? '${strings.t('legend_in_court')} ${(analytics.inCourtRatio * 100).round()}%'
        : strings.t('stats_tap_to_expand');

    final trajsWith3D = analytics.trajectories
        .where((t) => t.trajectory3D != null)
        .toList(growable: false);
    final summary3D = trajsWith3D.isNotEmpty
        ? '${math.max(upper.maxApexHeightM, lower.maxApexHeightM).toStringAsFixed(1)}m max'
        : strings.t('stats_tap_to_expand');

    final upperBio = analytics.upperBiomechanics;
    final lowerBio = analytics.lowerBiomechanics;
    final bioSummary = (upperBio.sampleCount > 0 || lowerBio.sampleCount > 0)
        ? '${upperBio.avgOverallScore.round()} vs ${lowerBio.avgOverallScore.round()}'
        : strings.t('stats_tap_to_expand');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CollapsibleStatsSectionCard(
          icon: Icons.bolt_rounded,
          title: strings.t('v104_speed_title'),
          summaryText: speedSummary,
          expanded: _expandedSections.contains('speed'),
          onToggle: () => _toggle('speed'),
          child: _ShuttleSpeedComparisonBody(
            analytics: analytics,
            strings: strings,
          ),
        ),
        const SizedBox(height: 8),
        CollapsibleStatsSectionCard(
          icon: Icons.threed_rotation_rounded,
          title: strings.t('v105_3d_title'),
          summaryText: summary3D,
          expanded: _expandedSections.contains('3d_profile'),
          onToggle: () => _toggle('3d_profile'),
          child: _Trajectory3DElevationBody(
            analytics: analytics,
            strings: strings,
          ),
        ),
        const SizedBox(height: 8),
        CollapsibleStatsSectionCard(
          icon: Icons.accessibility_new_rounded,
          title: strings.t('v105_bio_title'),
          summaryText: bioSummary,
          expanded: _expandedSections.contains('biomechanics'),
          onToggle: () => _toggle('biomechanics'),
          child: _StrokeBiomechanicsBody(
            upper: upperBio,
            lower: lowerBio,
            strings: strings,
          ),
        ),
        const SizedBox(height: 8),
        CollapsibleStatsSectionCard(
          icon: Icons.directions_run_rounded,
          title: strings.t('v103_avg_dist_title'),
          summaryText: distSummary,
          expanded: _expandedSections.contains('distance'),
          onToggle: () => _toggle('distance'),
          child: _MovementDistanceComparisonBody(
            upper: upper,
            lower: lower,
            strings: strings,
          ),
        ),
        const SizedBox(height: 8),
        CollapsibleStatsSectionCard(
          icon: Icons.speed_rounded,
          title: strings.t('v103_efficiency_title'),
          summaryText: effSummary,
          expanded: _expandedSections.contains('efficiency'),
          onToggle: () => _toggle('efficiency'),
          child: _MovementEfficiencyComparisonBody(
            upper: upper,
            lower: lower,
            strings: strings,
          ),
        ),
        const SizedBox(height: 8),
        CollapsibleStatsSectionCard(
          icon: Icons.category_outlined,
          title: strings.t('v103_shot_types_title'),
          summaryText: shotSummary,
          expanded: _expandedSections.contains('shot_types'),
          onToggle: () => _toggle('shot_types'),
          child: _ShotTypeAndServeZoneBody(
            upper: upper,
            lower: lower,
            strings: strings,
          ),
        ),
        const SizedBox(height: 8),
        CollapsibleStatsSectionCard(
          icon: Icons.grid_on_rounded,
          title: strings.t('v103_nine_grid_title'),
          summaryText: gridSummary,
          expanded: _expandedSections.contains('nine_grid'),
          onToggle: () => _toggle('nine_grid'),
          child: _NineGridDistributionBody(
            upperHalf: analytics.upperHalfLandingZones,
            lowerHalf: analytics.lowerHalfLandingZones,
            overall: analytics.overallLandingZones,
            strings: strings,
          ),
        ),
      ],
    );
  }
}

/// 统计页通用折叠小 Tab 卡片（复用于技战术对比模块、球员全场总结与分回合明细）。
class CollapsibleStatsSectionCard extends StatelessWidget {
  const CollapsibleStatsSectionCard({
    super.key,
    required this.icon,
    required this.title,
    required this.summaryText,
    required this.expanded,
    required this.onToggle,
    required this.child,
  });

  final IconData icon;
  final String title;
  final String summaryText;
  final bool expanded;
  final VoidCallback onToggle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Icon(icon, color: AppColors.courtGreen, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (!expanded && summaryText.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Flexible(
                      flex: 0,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.07),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          summaryText,
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.white70,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 4),
                  Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    size: 20,
                    color: Colors.white70,
                  ),
                ],
              ),
            ),
          ),
          if (expanded) ...[
            Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: child,
            ),
          ],
        ],
      ),
    );
  }
}

class _ShuttleSpeedComparisonBody extends StatefulWidget {
  const _ShuttleSpeedComparisonBody({
    required this.analytics,
    required this.strings,
  });

  final ShotAnalyticsSummary analytics;
  final AppStrings strings;

  @override
  State<_ShuttleSpeedComparisonBody> createState() =>
      _ShuttleSpeedComparisonBodyState();
}

class _ShuttleSpeedComparisonBodyState
    extends State<_ShuttleSpeedComparisonBody> {
  int _subTabIndex = 0; // 0: 走势与每拍明细, 1: 分球种均速, 2: Top 5 最快榜
  PlayerSide? _sideFilter;
  bool _showAllShots = false;

  String _shotLabel(ShotType t) => widget.strings.t(t.i18nKey);

  @override
  Widget build(BuildContext context) {
    final analytics = widget.analytics;
    final strings = widget.strings;
    final upper = analytics.upperMetrics;
    final lower = analytics.lowerMetrics;
    final allTrajs = analytics.trajectories;
    final speedShots = allTrajs
        .where((t) =>
            t.estimatedLaunchSpeedKmh != null &&
            t.estimatedLaunchSpeedKmh! > 0)
        .toList(growable: false);
    final hasSpeed = speedShots.isNotEmpty || allTrajs.isNotEmpty;
    final fastest = analytics.fastestShots;

    final indexedShots = <(int shotNo, ShuttleTrajectorySegment seg)>[
      for (var i = 0; i < allTrajs.length; i++) (i + 1, allTrajs[i]),
    ];
    final upperShotCount =
        indexedShots.where((e) => e.$2.hitter == PlayerSide.upper).length;
    final lowerShotCount =
        indexedShots.where((e) => e.$2.hitter == PlayerSide.lower).length;
    final filteredShots = _sideFilter == null
        ? indexedShots
        : indexedShots.where((e) => e.$2.hitter == _sideFilter).toList();
    final visibleShots = (!_showAllShots && filteredShots.length > 8)
        ? filteredShots.sublist(0, 8)
        : filteredShots;

    final maxAvgLaunch = math.max(
      40.0,
      math.max(upper.avgLaunchSpeedKmh, lower.avgLaunchSpeedKmh),
    );

    const priorityTypes = [
      ShotType.smash,
      ShotType.drive,
      ShotType.clear,
      ShotType.drop,
      ShotType.lift,
      ShotType.serveDeep,
      ShotType.serveShort,
    ];
    var maxTypeSpeed = 40.0;
    for (final t in priorityTypes) {
      maxTypeSpeed = math.max(
        maxTypeSpeed,
        math.max(
          upper.avgSpeedByShotType[t] ?? 0.0,
          lower.avgSpeedByShotType[t] ?? 0.0,
        ),
      );
    }

    if (!hasSpeed) {
      return Text(
        strings.t('tactical_no_data'),
        style: const TextStyle(color: Colors.white60, fontSize: 12),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: _SpeedPeakTile(
                label: '${strings.t('upper_player')} · ${strings.t('v104_peak_speed')}',
                speedKmh: upper.peakLaunchSpeedKmh,
                subtitle: upper.peakSpeedShotType != null
                    ? _shotLabel(upper.peakSpeedShotType!)
                    : '--',
                color: AppColors.upperPlayerRed,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _SpeedPeakTile(
                label: '${strings.t('lower_player')} · ${strings.t('v104_peak_speed')}',
                speedKmh: lower.peakLaunchSpeedKmh,
                subtitle: lower.peakSpeedShotType != null
                    ? _shotLabel(lower.peakSpeedShotType!)
                    : '--',
                color: AppColors.lowerPlayerBlue,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        _DualMetricBar(
          label: strings.t('v104_avg_launch_speed'),
          upperValue: upper.avgLaunchSpeedKmh,
          lowerValue: lower.avgLaunchSpeedKmh,
          maxScale: maxAvgLaunch,
          upperText: '${upper.avgLaunchSpeedKmh.round()} km/h',
          lowerText: '${lower.avgLaunchSpeedKmh.round()} km/h',
          upperLabel: strings.t('upper_player'),
          lowerLabel: strings.t('lower_player'),
        ),
        const SizedBox(height: 4),
        Text(
          '${strings.t('v104_avg_flight_speed')}: '
          '${strings.t('upper_player')} ${upper.avgFlightSpeedKmh.round()} km/h · '
          '${strings.t('lower_player')} ${lower.avgFlightSpeedKmh.round()} km/h',
          style: const TextStyle(fontSize: 11, color: Colors.white60),
        ),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              ChoiceChip(
                visualDensity: VisualDensity.compact,
                label: Text(
                  strings.t('stats_tab_timeline_detail'),
                  style: const TextStyle(fontSize: 11.5),
                ),
                selected: _subTabIndex == 0,
                onSelected: (_) => setState(() => _subTabIndex = 0),
              ),
              const SizedBox(width: 6),
              ChoiceChip(
                visualDensity: VisualDensity.compact,
                label: Text(
                  strings.t('stats_tab_by_shot_type'),
                  style: const TextStyle(fontSize: 11.5),
                ),
                selected: _subTabIndex == 1,
                onSelected: (_) => setState(() => _subTabIndex = 1),
              ),
              const SizedBox(width: 6),
              ChoiceChip(
                visualDensity: VisualDensity.compact,
                label: Text(
                  strings.t('stats_tab_top5'),
                  style: const TextStyle(fontSize: 11.5),
                ),
                selected: _subTabIndex == 2,
                onSelected: (_) => setState(() => _subTabIndex = 2),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (_subTabIndex == 0) ...[
          Text(
            strings.t('v104_speed_timeline'),
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: 118,
            width: double.infinity,
            child: Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: const Color(0xFF15191D),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.08),
                ),
              ),
              child: CustomPaint(
                painter: _SpeedTimelinePainter(shots: speedShots),
              ),
            ),
          ),
          if (indexedShots.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              strings.t('v104_all_shots_speed'),
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    '${strings.t('v104_filter_all')} (${indexedShots.length})',
                    style: const TextStyle(fontSize: 11),
                  ),
                  selected: _sideFilter == null,
                  onSelected: (_) => setState(() => _sideFilter = null),
                ),
                ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    '${strings.t('upper_player')} ($upperShotCount)',
                    style: const TextStyle(fontSize: 11),
                  ),
                  selected: _sideFilter == PlayerSide.upper,
                  onSelected: (_) =>
                      setState(() => _sideFilter = PlayerSide.upper),
                ),
                ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    '${strings.t('lower_player')} ($lowerShotCount)',
                    style: const TextStyle(fontSize: 11),
                  ),
                  selected: _sideFilter == PlayerSide.lower,
                  onSelected: (_) =>
                      setState(() => _sideFilter = PlayerSide.lower),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Container(
              decoration: BoxDecoration(
                color: const Color(0xFF15191D),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.08),
                ),
              ),
              child: Column(
                children: [
                  for (var i = 0; i < visibleShots.length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        color: Colors.white.withValues(alpha: 0.06),
                      ),
                    Builder(
                      builder: (context) {
                        final shotNo = visibleShots[i].$1;
                        final seg = visibleShots[i].$2;
                        final isUpper = seg.hitter == PlayerSide.upper;
                        final hitterText = seg.hitter == null
                            ? '--'
                            : (isUpper
                                ? strings.t('upper_player')
                                : strings.t('lower_player'));
                        final typeText = seg.shotType != null
                            ? strings.shortLabel(seg.shotType!.i18nKey)
                            : '--';
                        final launchKmh = seg.estimatedLaunchSpeedKmh;
                        final flightKmh = seg.avgFlightSpeedKmh;
                        return Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 34,
                                child: Text(
                                  '${strings.t('inspector_shot_prefix')}$shotNo${strings.t('inspector_shot_suffix')}',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.white60,
                                  ),
                                ),
                              ),
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: isUpper
                                      ? AppColors.upperPlayerRed
                                      : AppColors.lowerPlayerBlue,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  '$hitterText · $typeText'
                                  '${seg.rallyId != null ? ' · R${seg.rallyId}' : ''}'
                                  ' · F${seg.startFrame}',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: Colors.white70,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    launchKmh != null && launchKmh > 0
                                        ? '${launchKmh.round()} km/h'
                                        : '--',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.bold,
                                      color: launchKmh != null && launchKmh > 0
                                          ? const Color(0xFFFFD54F)
                                          : Colors.white38,
                                    ),
                                  ),
                                  if (flightKmh != null && flightKmh > 0)
                                    Text(
                                      'avg ${flightKmh.round()}',
                                      style: const TextStyle(
                                        fontSize: 9.5,
                                        color: Colors.white38,
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
            if (filteredShots.length > 8)
              Align(
                alignment: Alignment.center,
                child: TextButton.icon(
                  onPressed: () =>
                      setState(() => _showAllShots = !_showAllShots),
                  icon: Icon(
                    _showAllShots
                        ? Icons.keyboard_arrow_up
                        : Icons.keyboard_arrow_down,
                    size: 18,
                  ),
                  label: Text(
                    _showAllShots
                        ? strings.t('v104_collapse')
                        : '${strings.t('v104_expand_all')} (${filteredShots.length})',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
          ],
        ] else if (_subTabIndex == 1) ...[
          Text(
            strings.t('v104_speed_by_shot'),
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          if (!priorityTypes.any(
            (t) =>
                (upper.avgSpeedByShotType[t] ?? 0) > 0 ||
                (lower.avgSpeedByShotType[t] ?? 0) > 0,
          ))
            Text(
              strings.t('tactical_no_data'),
              style: const TextStyle(color: Colors.white60, fontSize: 12),
            )
          else
            for (final t in priorityTypes)
              if ((upper.avgSpeedByShotType[t] ?? 0) > 0 ||
                  (lower.avgSpeedByShotType[t] ?? 0) > 0) ...[
                _DualMetricBar(
                  label: _shotLabel(t),
                  upperValue: upper.avgSpeedByShotType[t] ?? 0.0,
                  lowerValue: lower.avgSpeedByShotType[t] ?? 0.0,
                  maxScale: maxTypeSpeed,
                  upperText: (upper.avgSpeedByShotType[t] ?? 0) > 0
                      ? '${upper.avgSpeedByShotType[t]!.round()} km/h'
                      : '--',
                  lowerText: (lower.avgSpeedByShotType[t] ?? 0) > 0
                      ? '${lower.avgSpeedByShotType[t]!.round()} km/h'
                      : '--',
                  upperLabel: strings.t('upper_player'),
                  lowerLabel: strings.t('lower_player'),
                ),
                const SizedBox(height: 6),
              ],
        ] else ...[
          Text(
            strings.t('v104_top5_fastest'),
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          if (fastest.isEmpty)
            Text(
              strings.t('tactical_no_data'),
              style: const TextStyle(color: Colors.white60, fontSize: 12),
            )
          else
            for (var idx = 0; idx < fastest.length; idx++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    SizedBox(
                      width: 24,
                      child: Text(
                        '#${idx + 1}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: idx == 0
                              ? const Color(0xFFFFD54F)
                              : Colors.white60,
                        ),
                      ),
                    ),
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: fastest[idx].hitter == PlayerSide.upper
                            ? AppColors.upperPlayerRed
                            : AppColors.lowerPlayerBlue,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${fastest[idx].hitter == PlayerSide.upper ? strings.t('upper_player') : strings.t('lower_player')}'
                        '${fastest[idx].shotType != null ? ' · ${_shotLabel(fastest[idx].shotType!)}' : ''}'
                        '${fastest[idx].rallyId != null ? ' · ${strings.t('rally')} ${fastest[idx].rallyId}' : ''}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: Colors.white70,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      '${fastest[idx].launchSpeedKmh.round()} km/h',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFFFFD54F),
                      ),
                    ),
                  ],
                ),
              ),
        ],
        const SizedBox(height: 8),
        Text(
          strings.t('v104_speed_footnote'),
          style: const TextStyle(fontSize: 10.5, color: Colors.white54),
        ),
      ],
    );
  }
}

class _SpeedPeakTile extends StatelessWidget {
  const _SpeedPeakTile({
    required this.label,
    required this.speedKmh,
    required this.subtitle,
    required this.color,
  });

  final String label;
  final double speedKmh;
  final String subtitle;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Column(
        children: [
          Text(
            label,
            style: const TextStyle(fontSize: 11, color: Colors.white70),
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 4),
          Text(
            speedKmh > 0 ? '${speedKmh.round()} km/h' : '--',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: const TextStyle(fontSize: 10.5, color: Colors.white60),
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _SpeedTimelinePainter extends CustomPainter {
  _SpeedTimelinePainter({required this.shots});

  final List<ShuttleTrajectorySegment> shots;

  @override
  void paint(Canvas canvas, Size size) {
    if (shots.isEmpty) return;
    const leftPad = 32.0;
    const rightPad = 10.0;
    const topPad = 14.0;
    const bottomPad = 12.0;
    final plotW = math.max(10.0, size.width - leftPad - rightPad);
    final plotH = math.max(10.0, size.height - topPad - bottomPad);

    var peakVal = 100.0;
    var peakIdx = 0;
    for (var i = 0; i < shots.length; i++) {
      final v = shots[i].estimatedLaunchSpeedKmh ?? 0.0;
      if (v > peakVal) {
        peakVal = v;
        peakIdx = i;
      }
    }
    final maxScale = ((peakVal / 50.0).ceil() * 50.0).clamp(150.0, 400.0);

    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.10)
      ..strokeWidth = 1.0;

    for (final tick in [0.0, maxScale * 0.5, maxScale]) {
      final y = topPad + plotH * (1.0 - tick / maxScale);
      canvas.drawLine(Offset(leftPad, y), Offset(leftPad + plotW, y), gridPaint);
      final tp = TextPainter(
        text: TextSpan(
          text: '${tick.round()}',
          style: const TextStyle(color: Colors.white54, fontSize: 9.5),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(2, y - tp.height / 2));
    }

    final pts = <Offset>[];
    for (var i = 0; i < shots.length; i++) {
      final fracX = shots.length == 1 ? 0.5 : i / (shots.length - 1);
      final x = leftPad + fracX * plotW;
      final v = (shots[i].estimatedLaunchSpeedKmh ?? 0.0).clamp(0.0, maxScale);
      final y = topPad + plotH * (1.0 - v / maxScale);
      pts.add(Offset(x, y));
    }

    if (pts.length >= 2) {
      final path = Path()..moveTo(pts.first.dx, pts.first.dy);
      for (var i = 1; i < pts.length; i++) {
        path.lineTo(pts[i].dx, pts[i].dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.35)
          ..strokeWidth = 1.6
          ..style = PaintingStyle.stroke,
      );
    }

    for (var i = 0; i < pts.length; i++) {
      final pt = pts[i];
      final color = shots[i].hitter == PlayerSide.upper
          ? AppColors.upperPlayerRed
          : AppColors.lowerPlayerBlue;
      final isPeak = i == peakIdx;
      canvas.drawCircle(pt, isPeak ? 4.8 : 3.2, Paint()..color = color);
      if (isPeak) {
        canvas.drawCircle(
          pt,
          4.8,
          Paint()
            ..color = const Color(0xFFFFD54F)
            ..strokeWidth = 1.6
            ..style = PaintingStyle.stroke,
        );
        final peakLabel = '${(shots[i].estimatedLaunchSpeedKmh ?? 0).round()} km/h';
        final tp = TextPainter(
          text: TextSpan(
            text: peakLabel,
            style: const TextStyle(
              color: Color(0xFFFFD54F),
              fontSize: 9.5,
              fontWeight: FontWeight.bold,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(
          canvas,
          Offset(
            (pt.dx - tp.width / 2).clamp(leftPad, size.width - tp.width - 2),
            math.max(0.0, pt.dy - tp.height - 4),
          ),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SpeedTimelinePainter oldDelegate) =>
      oldDelegate.shots != shots;
}

class _MovementDistanceComparisonBody extends StatelessWidget {
  const _MovementDistanceComparisonBody({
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

    if (!hasShots) {
      return Text(
        strings.t('tactical_no_data'),
        style: const TextStyle(color: Colors.white60, fontSize: 12),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _DualMetricBar(
          label: strings.t('v103_path_per_shot'),
          upperValue: upper.avgPathDistancePerShot,
          lowerValue: lower.avgPathDistancePerShot,
          maxScale: maxPath,
          upperText: '${upper.avgPathDistancePerShot.toStringAsFixed(2)} $unit',
          lowerText: '${lower.avgPathDistancePerShot.toStringAsFixed(2)} $unit',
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
        Text(
          '${strings.t('v103_max_single_shot')}: '
          '${strings.t('upper_player')} ${upper.maxSingleShotDistance.toStringAsFixed(2)}$unitM · '
          '${strings.t('lower_player')} ${lower.maxSingleShotDistance.toStringAsFixed(2)}$unitM',
          style: const TextStyle(fontSize: 11.5, color: Colors.white70),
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
    );
  }
}

class _MovementEfficiencyComparisonBody extends StatelessWidget {
  const _MovementEfficiencyComparisonBody({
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
    if (!hasShots) {
      return Text(
        strings.t('tactical_no_data'),
        style: const TextStyle(color: Colors.white60, fontSize: 12),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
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
    );
  }
}

class _ShotTypeAndServeZoneBody extends StatelessWidget {
  const _ShotTypeAndServeZoneBody({
    required this.upper,
    required this.lower,
    required this.strings,
  });

  final PlayerTacticalMetrics upper;
  final PlayerTacticalMetrics lower;
  final AppStrings strings;

  String _shotLabel(ShotType t) => strings.t(t.i18nKey);

  @override
  Widget build(BuildContext context) {
    final total = upper.totalClassifiedShots + lower.totalClassifiedShots;
    var maxCat = 1;
    for (final t in ShotType.values) {
      maxCat = math.max(maxCat, upper.shotTypeCounts[t] ?? 0);
      maxCat = math.max(maxCat, lower.shotTypeCounts[t] ?? 0);
    }

    if (total == 0) {
      return Text(
        strings.t('tactical_no_data'),
        style: const TextStyle(color: Colors.white60, fontSize: 12),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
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
        Text(
          '${strings.t('v103_cross_court_ratio')}: '
          '${strings.t('upper_player')} ${(upper.crossCourtRatio * 100).round()}% · '
          '${strings.t('lower_player')} ${(lower.crossCourtRatio * 100).round()}%',
          style: const TextStyle(fontSize: 12, color: Colors.white70),
        ),
        const SizedBox(height: 10),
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
    );
  }
}

class _NineGridDistributionBody extends StatelessWidget {
  const _NineGridDistributionBody({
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
    if (overall.totalCount == 0) {
      return Text(
        strings.t('tactical_no_data'),
        style: const TextStyle(color: Colors.white60, fontSize: 12),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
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

class _Trajectory3DElevationBody extends StatefulWidget {
  const _Trajectory3DElevationBody({
    required this.analytics,
    required this.strings,
  });

  final ShotAnalyticsSummary analytics;
  final AppStrings strings;

  @override
  State<_Trajectory3DElevationBody> createState() =>
      _Trajectory3DElevationBodyState();
}

class _Trajectory3DElevationBodyState extends State<_Trajectory3DElevationBody> {
  PlayerSide? _sideFilter;

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    final upper = widget.analytics.upperMetrics;
    final lower = widget.analytics.lowerMetrics;
    final all3D = widget.analytics.trajectories
        .where((t) => t.trajectory3D != null && t.trajectory3D!.points3D.length >= 2)
        .toList(growable: false);

    if (all3D.isEmpty) {
      return Text(
        strings.t('tactical_no_data'),
        style: const TextStyle(color: Colors.white60, fontSize: 12),
      );
    }

    final filtered = _sideFilter == null
        ? all3D
        : all3D.where((t) => t.hitter == _sideFilter).toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _DualMetricBar(
          label: strings.t('v105_net_clearance'),
          upperValue: math.max(0.0, upper.avgNetClearanceM),
          lowerValue: math.max(0.0, lower.avgNetClearanceM),
          maxScale: 2.5,
          upperText: '${(upper.avgNetClearanceM * 100).round()} cm',
          lowerText: '${(lower.avgNetClearanceM * 100).round()} cm',
          upperLabel: strings.t('upper_player'),
          lowerLabel: strings.t('lower_player'),
        ),
        const SizedBox(height: 8),
        _DualMetricBar(
          label: strings.t('v105_apex_height'),
          upperValue: upper.maxApexHeightM,
          lowerValue: lower.maxApexHeightM,
          maxScale: math.max(
            4.0,
            math.max(upper.maxApexHeightM, lower.maxApexHeightM),
          ),
          upperText: '${upper.maxApexHeightM.toStringAsFixed(2)} m',
          lowerText: '${lower.maxApexHeightM.toStringAsFixed(2)} m',
          upperLabel: strings.t('upper_player'),
          lowerLabel: strings.t('lower_player'),
        ),
        if (upper.avgSmashAngleDeg != 0 || lower.avgSmashAngleDeg != 0) ...[
          const SizedBox(height: 6),
          Text(
            '${strings.t('v105_smash_angle')}: '
            '${strings.t('upper_player')} ${upper.avgSmashAngleDeg.toStringAsFixed(1)}° · '
            '${strings.t('lower_player')} ${lower.avgSmashAngleDeg.toStringAsFixed(1)}°',
            style: const TextStyle(fontSize: 11.5, color: Colors.white70),
          ),
        ],
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          children: [
            ChoiceChip(
              visualDensity: VisualDensity.compact,
              label: Text(
                '${strings.t('v104_filter_all')} (${all3D.length})',
                style: const TextStyle(fontSize: 11),
              ),
              selected: _sideFilter == null,
              onSelected: (_) => setState(() => _sideFilter = null),
            ),
            ChoiceChip(
              visualDensity: VisualDensity.compact,
              label: Text(
                strings.t('upper_player'),
                style: const TextStyle(fontSize: 11),
              ),
              selected: _sideFilter == PlayerSide.upper,
              onSelected: (_) => setState(() => _sideFilter = PlayerSide.upper),
            ),
            ChoiceChip(
              visualDensity: VisualDensity.compact,
              label: Text(
                strings.t('lower_player'),
                style: const TextStyle(fontSize: 11),
              ),
              selected: _sideFilter == PlayerSide.lower,
              onSelected: (_) => setState(() => _sideFilter = PlayerSide.lower),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          strings.t('v105_3d_side_view'),
          style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 145,
          width: double.infinity,
          child: Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: const Color(0xFF15191D),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.08),
              ),
            ),
            child: CustomPaint(
              painter: _SideElevationProfilePainter(segments: filtered),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          strings.t('v105_3d_footnote'),
          style: const TextStyle(fontSize: 10.5, color: Colors.white54),
        ),
      ],
    );
  }
}

class _SideElevationProfilePainter extends CustomPainter {
  _SideElevationProfilePainter({required this.segments});

  final List<ShuttleTrajectorySegment> segments;

  @override
  void paint(Canvas canvas, Size size) {
    if (segments.isEmpty) return;
    const padL = 28.0;
    const padR = 10.0;
    const padT = 12.0;
    const padB = 16.0;
    final plotW = math.max(10.0, size.width - padL - padR);
    final plotH = math.max(10.0, size.height - padT - padB);

    var maxZ = 5.0;
    for (final seg in segments) {
      final t3d = seg.trajectory3D;
      if (t3d != null && t3d.apexHeightM + 0.5 > maxZ) {
        maxZ = math.min(9.0, (t3d.apexHeightM + 0.8).ceilToDouble());
      }
    }

    double mapX(double courtY) =>
        padL + (courtY.clamp(0.0, CourtConstants.courtLength) / CourtConstants.courtLength) * plotW;
    double mapZ(double heightZ) =>
        padT + (1.0 - (heightZ.clamp(0.0, maxZ) / maxZ)) * plotH;

    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.10)
      ..strokeWidth = 1.0;

    for (final tick in [0.0, maxZ * 0.5, maxZ]) {
      final py = mapZ(tick);
      canvas.drawLine(Offset(padL, py), Offset(padL + plotW, py), gridPaint);
      final tp = TextPainter(
        text: TextSpan(
          text: '${tick.toStringAsFixed(0)}m',
          style: const TextStyle(color: Colors.white54, fontSize: 9),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(2, py - tp.height / 2));
    }

    // 球网垂直柱（y = 6.7m, height = 1.524m）
    final netX = mapX(CourtConstants.netY);
    canvas.drawLine(
      Offset(netX, mapZ(0.0)),
      Offset(netX, mapZ(CourtConstants.netHeight)),
      Paint()
        ..color = AppColors.courtGreen
        ..strokeWidth = 2.6,
    );

    for (final seg in segments) {
      final pts = seg.trajectory3D?.points3D;
      if (pts == null || pts.length < 2) continue;
      final col = seg.hitter == PlayerSide.upper
          ? AppColors.upperPlayerRed
          : AppColors.lowerPlayerBlue;
      final path = Path()..moveTo(mapX(pts.first.y), mapZ(pts.first.z));
      for (var i = 1; i < pts.length; i++) {
        path.lineTo(mapX(pts[i].y), mapZ(pts[i].z));
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = col.withValues(alpha: 0.78)
          ..strokeWidth = 1.8
          ..style = PaintingStyle.stroke,
      );
      canvas.drawCircle(
        Offset(mapX(pts.first.y), mapZ(pts.first.z)),
        2.8,
        Paint()..color = col,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SideElevationProfilePainter oldDelegate) =>
      oldDelegate.segments != segments;
}

class _StrokeBiomechanicsBody extends StatelessWidget {
  const _StrokeBiomechanicsBody({
    required this.upper,
    required this.lower,
    required this.strings,
  });

  final PlayerBiomechanicsSummary upper;
  final PlayerBiomechanicsSummary lower;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final hasData = upper.sampleCount > 0 || lower.sampleCount > 0;
    if (!hasData) {
      return Text(
        strings.t('tactical_no_data'),
        style: const TextStyle(color: Colors.white60, fontSize: 12),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: _ScoreTile(
                label: '${strings.t('upper_player')} · ${strings.t('v105_bio_score')}',
                score: upper.avgOverallScore,
                color: AppColors.upperPlayerRed,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _ScoreTile(
                label: '${strings.t('lower_player')} · ${strings.t('v105_bio_score')}',
                score: lower.avgOverallScore,
                color: AppColors.lowerPlayerBlue,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (upper.avgElbowExtensionDeg > 0 || lower.avgElbowExtensionDeg > 0) ...[
          _DualMetricBar(
            label: strings.t('v105_elbow_angle'),
            upperValue: upper.avgElbowExtensionDeg,
            lowerValue: lower.avgElbowExtensionDeg,
            maxScale: 180.0,
            upperText: upper.avgElbowExtensionDeg > 0
                ? '${upper.avgElbowExtensionDeg.round()}°'
                : '--',
            lowerText: lower.avgElbowExtensionDeg > 0
                ? '${lower.avgElbowExtensionDeg.round()}°'
                : '--',
            upperLabel: strings.t('upper_player'),
            lowerLabel: strings.t('lower_player'),
          ),
          const SizedBox(height: 8),
        ],
        _DualMetricBar(
          label: strings.t('v105_contact_height'),
          upperValue: upper.avgContactHeightRatio,
          lowerValue: lower.avgContactHeightRatio,
          maxScale: 1.5,
          upperText: upper.avgContactHeightRatio > 0
              ? '${upper.avgContactHeightRatio.toStringAsFixed(2)}x'
              : '--',
          lowerText: lower.avgContactHeightRatio > 0
              ? '${lower.avgContactHeightRatio.toStringAsFixed(2)}x'
              : '--',
          upperLabel: strings.t('upper_player'),
          lowerLabel: strings.t('lower_player'),
        ),
        const SizedBox(height: 8),
        _DualMetricBar(
          label: strings.t('v105_snap_vel'),
          upperValue: upper.avgSnapAngularVelDegPerSec,
          lowerValue: lower.avgSnapAngularVelDegPerSec,
          maxScale: math.max(
            600.0,
            math.max(
              upper.avgSnapAngularVelDegPerSec,
              lower.avgSnapAngularVelDegPerSec,
            ),
          ),
          upperText: upper.avgSnapAngularVelDegPerSec > 0
              ? '${upper.avgSnapAngularVelDegPerSec.round()}°/s'
              : '--',
          lowerText: lower.avgSnapAngularVelDegPerSec > 0
              ? '${lower.avgSnapAngularVelDegPerSec.round()}°/s'
              : '--',
          upperLabel: strings.t('upper_player'),
          lowerLabel: strings.t('lower_player'),
        ),
        const SizedBox(height: 8),
        _DualMetricBar(
          label: strings.t('v105_prep_ratio'),
          upperValue: upper.preparationReadyRatio,
          lowerValue: lower.preparationReadyRatio,
          maxScale: 1.0,
          upperText: '${(upper.preparationReadyRatio * 100).round()}%',
          lowerText: '${(lower.preparationReadyRatio * 100).round()}%',
          upperLabel: strings.t('upper_player'),
          lowerLabel: strings.t('lower_player'),
        ),
        const Divider(height: 18),
        Text(
          strings.t('v105_bio_advice'),
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        if (upper.sampleCount > 0)
          _AdviceBanner(
            playerLabel: strings.t('upper_player'),
            color: AppColors.upperPlayerRed,
            tips: upper.topTips.map((e) => strings.t(e.i18nKey)).toList(),
          ),
        if (lower.sampleCount > 0) ...[
          const SizedBox(height: 6),
          _AdviceBanner(
            playerLabel: strings.t('lower_player'),
            color: AppColors.lowerPlayerBlue,
            tips: lower.topTips.map((e) => strings.t(e.i18nKey)).toList(),
          ),
        ],
      ],
    );
  }
}

class _AdviceBanner extends StatelessWidget {
  const _AdviceBanner({
    required this.playerLabel,
    required this.color,
    required this.tips,
  });

  final String playerLabel;
  final Color color;
  final List<String> tips;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(8),
        border: Border(left: BorderSide(color: color, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            playerLabel,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
          const SizedBox(height: 2),
          for (final tip in tips)
            Text(
              '• $tip',
              style: const TextStyle(fontSize: 11.5, color: Colors.white70),
            ),
        ],
      ),
    );
  }
}
