import 'package:flutter/material.dart';

import '../../core/i18n/app_strings.dart';
import '../../core/theme/app_theme.dart';
import '../../domain/models/detection_record.dart';

/// 半透明实时球员运动学统计 HUD（对标 Python 版 StatsVisualizer，支持中/英/日三语）。
class StatsHudOverlay extends StatelessWidget {
  const StatsHudOverlay({
    super.key,
    required this.snapshot,
    required this.strings,
  });

  final MatchMovementSnapshot snapshot;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 196,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.62),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(Icons.sports_tennis,
                  color: AppColors.shuttleAmber, size: 15),
              const SizedBox(width: 6),
              Text(
                '${strings.t('rally')}: ${snapshot.rallyCount}',
                style: const TextStyle(
                  color: AppColors.shuttleAmber,
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
            ],
          ),
          const Divider(color: Colors.white24, height: 12),
          _PlayerHudBlock(
            title: strings.t('upper_player'),
            color: AppColors.upperPlayerYellowCyan,
            stats: snapshot.upper,
            strings: strings,
          ),
          const SizedBox(height: 8),
          _PlayerHudBlock(
            title: strings.t('lower_player'),
            color: AppColors.lowerPlayerMagenta,
            stats: snapshot.lower,
            strings: strings,
          ),
        ],
      ),
    );
  }
}

class _PlayerHudBlock extends StatelessWidget {
  const _PlayerHudBlock({
    required this.title,
    required this.color,
    required this.stats,
    required this.strings,
  });

  final String title;
  final Color color;
  final PlayerMovementStats stats;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final unitSpd = strings.t('unit_speed');
    final unitDist = strings.t('unit_distance');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            color: color,
            fontWeight: FontWeight.w700,
            fontSize: 12,
          ),
        ),
        const SizedBox(height: 2),
        _line('${strings.t('current_speed')}:',
            '${stats.currentSpeed.toStringAsFixed(2)} $unitSpd'),
        _line('${strings.t('max_speed')}:',
            '${stats.matchMaxSpeed.toStringAsFixed(2)} $unitSpd'),
        _line('${strings.t('total_distance')}:',
            '${stats.matchDistance.toStringAsFixed(2)} $unitDist'),
      ],
    );
  }

  Widget _line(String k, String v) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(k, style: const TextStyle(color: Colors.white70, fontSize: 11)),
        Text(
          v,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}
