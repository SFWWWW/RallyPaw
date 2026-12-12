import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_theme.dart';
import '../../pipeline/pipeline_state.dart';
import '../providers/app_providers.dart';
import '../widgets/stats_hud_overlay.dart';

/// 分析进度页（实时进度百分比、帧数、FPS、预估剩余时间、暂停/继续/取消按钮）。
class AnalysisProgressScreen extends ConsumerWidget {
  const AnalysisProgressScreen({super.key});

  String _formatEta(double? sec) {
    if (sec == null || sec.isNaN || sec.isInfinite) return '--:--';
    final total = sec.round().clamp(0, 86400);
    final m = total ~/ 60;
    final s = total % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStringsProvider);
    final st = ref.watch(pipelineControllerProvider);
    final ctrl = ref.read(pipelineControllerProvider.notifier);

    final percent = (st.progress * 100).toStringAsFixed(1);
    final isRunning = st.status == PipelineStatus.running ||
        st.status == PipelineStatus.initializing;
    final isPaused = st.status == PipelineStatus.paused;
    final isDone = st.status == PipelineStatus.completed;

    return Scaffold(
      appBar: AppBar(title: Text(s.t('progress_title'))),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Center(
            child: SizedBox(
              width: 170,
              height: 170,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  SizedBox(
                    width: 164,
                    height: 164,
                    child: CircularProgressIndicator(
                      value: st.status == PipelineStatus.initializing
                          ? null
                          : st.progress,
                      strokeWidth: 10,
                      backgroundColor: AppColors.darkBorder,
                    ),
                  ),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        isDone ? '100%' : '$percent%',
                        style: Theme.of(context)
                            .textTheme
                            .headlineMedium
                            ?.copyWith(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        st.status.name.toUpperCase(),
                        style: const TextStyle(
                          color: AppColors.courtGreen,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (st.turboMode) ...[
                        const SizedBox(height: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.courtGreen.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Text(
                            '⚡ TURBO',
                            style: TextStyle(
                              color: AppColors.courtGreen,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 24),

          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  _MetricRow(
                    label: s.t('processed_frames'),
                    value:
                        '${st.processedFrames} / ${st.totalFrames ?? "--"}',
                  ),
                  const SizedBox(height: 8),
                  _MetricRow(
                    label: s.t('eta_remaining'),
                    value: _formatEta(st.etaSeconds),
                  ),
                  const SizedBox(height: 8),
                  _MetricRow(
                    label: 'Speed',
                    value: '${st.fpsProcessing.toStringAsFixed(1)} FPS',
                  ),
                  const SizedBox(height: 8),
                  _MetricRow(
                    label: s.t('rally'),
                    value: '${st.latestStats.rallyCount}',
                  ),
                  if (st.turboMode || st.poseSkippedFrames > 0) ...[
                    const SizedBox(height: 8),
                    _MetricRow(
                      label: s.t('turbo_pose_skipped'),
                      value: '${st.poseSkippedFrames}',
                    ),
                  ],
                ],
              ),
            ),
          ),

          const SizedBox(height: 16),

          Center(
            child: StatsHudOverlay(snapshot: st.latestStats, strings: s),
          ),

          if (st.errorMessage != null) ...[
            const SizedBox(height: 16),
            Card(
              color: Colors.red.withValues(alpha: 0.16),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  st.errorMessage!,
                  style: const TextStyle(color: Colors.redAccent),
                ),
              ),
            ),
          ],

          const SizedBox(height: 24),

          if (isRunning || isPaused)
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: isPaused ? ctrl.resume : ctrl.pause,
                    icon: Icon(isPaused ? Icons.play_arrow : Icons.pause),
                    label: Text(isPaused ? s.t('resume') : s.t('pause')),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: ctrl.cancel,
                    icon: const Icon(Icons.stop),
                    label: Text(s.t('cancel')),
                  ),
                ),
              ],
            ),

          if (isDone)
            FilledButton.icon(
              onPressed: () => context.pushReplacement('/result-viewer'),
              icon: const Icon(Icons.bar_chart_rounded),
              label: Text(s.t('view_results')),
            ),
        ],
      ),
    );
  }
}

class _MetricRow extends StatelessWidget {
  const _MetricRow({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: const TextStyle(color: Colors.white70)),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
      ],
    );
  }
}
