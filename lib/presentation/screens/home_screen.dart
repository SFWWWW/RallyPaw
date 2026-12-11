import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_theme.dart';
import '../providers/app_providers.dart';

/// 首页 / 仪表盘（需求文档 4.2：分析历史列表、快速开始按钮、使用统计、实时分析预留入口）。
class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStringsProvider);
    final historyAsync = ref.watch(historyListProvider);
    final modelsAsync = ref.watch(modelListProvider);

    final historyList = historyAsync.valueOrNull ?? const [];
    final totalRallies =
        historyList.fold<int>(0, (sum, item) => sum + item.rallyCount);
    final readyModels =
        modelsAsync.valueOrNull?.where((m) => m.bundled).length ?? 2;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              s.t('app_title'),
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 19),
            ),
            Text(
              s.t('app_subtitle'),
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: Colors.white60),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: s.t('nav_settings'),
            onPressed: () => context.push('/settings'),
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // 顶部操作主卡片
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  AppColors.courtGreen.withValues(alpha: 0.22),
                  AppColors.lowerPlayerBlue.withValues(alpha: 0.14),
                ],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: AppColors.courtGreen.withValues(alpha: 0.35),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppColors.courtGreen.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.sports_tennis,
                        color: AppColors.courtGreen,
                        size: 28,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s.t('quick_start'),
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium
                                ?.copyWith(fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'YOLO11-Pose / RTMPose + YOLO11-Ball · ONNX',
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(color: Colors.white70),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () => context.push('/video-select'),
                        icon: const Icon(Icons.video_library_outlined),
                        label: Text(s.t('quick_start')),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(s.t('realtime_coming_soon'))),
                      );
                    },
                    icon: const Icon(Icons.videocam_outlined),
                    label: Text(s.t('realtime_preview')),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 16),

          // 使用统计指标行
          Row(
            children: [
              Expanded(
                child: _StatCard(
                  icon: Icons.movie_outlined,
                  label: s.t('stat_matches'),
                  value: '${historyList.length}',
                  accent: AppColors.courtGreen,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _StatCard(
                  icon: Icons.timeline,
                  label: s.t('stat_rallies'),
                  value: '$totalRallies',
                  accent: AppColors.shuttleAmber,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _StatCard(
                  icon: Icons.memory,
                  label: s.t('stat_models'),
                  value: '$readyModels',
                  accent: AppColors.lowerPlayerBlue,
                ),
              ),
            ],
          ),

          const SizedBox(height: 22),

          // 历史分析列表
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                s.t('history_title'),
                style: Theme.of(context)
                    .textTheme
                    .titleMedium
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
              IconButton(
                onPressed: () =>
                    ref.read(historyListProvider.notifier).refresh(),
                icon: const Icon(Icons.refresh, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 8),

          historyAsync.when(
            loading: () => const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (err, _) => Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text('$err'),
              ),
            ),
            data: (items) {
              if (items.isEmpty) {
                return Card(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 32,
                    ),
                    child: Column(
                      children: [
                        const Icon(
                          Icons.analytics_outlined,
                          size: 42,
                          color: Colors.white38,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          s.t('history_empty'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white60),
                        ),
                      ],
                    ),
                  ),
                );
              }

              return Column(
                children: items.map((item) {
                  return Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 6,
                      ),
                      leading: CircleAvatar(
                        backgroundColor:
                            AppColors.courtGreen.withValues(alpha: 0.16),
                        child: const Icon(
                          Icons.play_arrow_rounded,
                          color: AppColors.courtGreen,
                        ),
                      ),
                      title: Text(
                        item.videoName,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        '${item.poseFamily} · ${item.rallyCount} ${s.t('rally')} · '
                        '${item.durationSec.toStringAsFixed(1)}s',
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline, size: 20),
                        onPressed: () => ref
                            .read(historyListProvider.notifier)
                            .delete(item.id),
                      ),
                      onTap: () async {
                        final res = await loadHistoryAsResult(item);
                        ref.read(activeResultProvider.notifier).state = res;
                        if (context.mounted) {
                          context.push('/result-viewer');
                        }
                      },
                    ),
                  );
                }).toList(),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.icon,
    required this.label,
    required this.value,
    required this.accent,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: accent, size: 20),
            const SizedBox(height: 8),
            Text(
              value,
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
            ),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: Colors.white60),
            ),
          ],
        ),
      ),
    );
  }
}
