import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/i18n/app_strings.dart';
import '../../domain/models/analysis_config.dart';
import '../providers/app_providers.dart';

/// 分析参数配置页（模型选择、模式档位、多语言切换、GPU/NPU 硬件加速与各图层开关）。
class AnalysisConfigScreen extends ConsumerWidget {
  const AnalysisConfigScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStringsProvider);
    final draft = ref.watch(workflowDraftProvider);
    final cfg = draft.config;
    final currentLang = ref.watch(appLanguageProvider);

    void updateConfig(AnalysisConfig next) {
      ref.read(workflowDraftProvider.notifier).state =
          draft.copyWith(config: next);
    }

    return Scaffold(
      appBar: AppBar(title: Text(s.t('config_title'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // v1.01 极速模式核心配置卡片
          Card(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(
                color: cfg.turboMode
                    ? Theme.of(context).colorScheme.primary
                    : Colors.transparent,
                width: 1.5,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  title: Text(
                    s.t('turbo_mode_title'),
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  subtitle: Text(s.t('turbo_mode_subtitle')),
                  secondary: Icon(
                    Icons.rocket_launch_rounded,
                    color: cfg.turboMode
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                  value: cfg.turboMode,
                  onChanged: (v) => updateConfig(cfg.withTurboMode(v)),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: Text(
                    s.t('turbo_frame_stride'),
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  child: SegmentedButton<int>(
                    segments: const [
                      ButtonSegment(value: 1, label: Text('1x (30fps)')),
                      ButtonSegment(value: 2, label: Text('2x (15fps)')),
                      ButtonSegment(value: 3, label: Text('3x (10fps)')),
                    ],
                    selected: {cfg.frameStride.clamp(1, 3)},
                    onSelectionChanged: (set) => updateConfig(
                      cfg.copyWith(
                        frameStride: set.first,
                        turboMode: set.first > 1 || cfg.poseInferenceInterval > 1,
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: Text(
                    s.t('turbo_pose_interval'),
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  child: SegmentedButton<int>(
                    segments: const [
                      ButtonSegment(value: 1, label: Text('1')),
                      ButtonSegment(value: 2, label: Text('2')),
                      ButtonSegment(value: 3, label: Text('3')),
                      ButtonSegment(value: 5, label: Text('5')),
                    ],
                    selected: {
                      const [1, 2, 3, 5].contains(cfg.poseInferenceInterval)
                          ? cfg.poseInferenceInterval
                          : 1
                    },
                    onSelectionChanged: (set) => updateConfig(
                      cfg.copyWith(
                        poseInferenceInterval: set.first,
                        turboMode: set.first > 1 || cfg.frameStride > 1,
                      ),
                    ),
                  ),
                ),
                SwitchListTile(
                  title: Text(s.t('turbo_parallel')),
                  value: cfg.useParallelInference,
                  onChanged: (v) =>
                      updateConfig(cfg.copyWith(useParallelInference: v)),
                ),
                SwitchListTile(
                  title: Text(s.t('turbo_dynamic_ball_roi')),
                  value: cfg.useDynamicBallRoi,
                  onChanged: (v) =>
                      updateConfig(cfg.copyWith(useDynamicBallRoi: v)),
                ),
                SwitchListTile(
                  title: Text(s.t('turbo_skip_video')),
                  value: cfg.skipVideoEncoding,
                  onChanged: (v) =>
                      updateConfig(cfg.copyWith(skipVideoEncoding: v)),
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.t('pose_family'),
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<PoseModelFamily>(
                    initialValue: cfg.poseFamily,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: PoseModelFamily.values
                        .map(
                          (f) => DropdownMenuItem(
                            value: f,
                            child: Text(f.label),
                          ),
                        )
                        .toList(),
                    onChanged: (v) {
                      if (v != null) updateConfig(cfg.copyWith(poseFamily: v));
                    },
                  ),
                  const SizedBox(height: 16),
                  Text(
                    s.t('pose_mode'),
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<ModelTier>(
                    segments: [
                      ButtonSegment(
                        value: ModelTier.lightweight,
                        label: Text(s.t('mode_lightweight').split('（').first),
                      ),
                      ButtonSegment(
                        value: ModelTier.balanced,
                        label: Text(s.t('mode_balanced').split('（').first),
                      ),
                      ButtonSegment(
                        value: ModelTier.performance,
                        label: Text(s.t('mode_performance').split('（').first),
                      ),
                    ],
                    selected: {cfg.poseMode},
                    onSelectionChanged: (set) =>
                        updateConfig(cfg.copyWith(poseMode: set.first)),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    s.t('language_setting'),
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<AppLanguage>(
                    segments: AppLanguage.values
                        .map(
                          (l) => ButtonSegment(
                            value: l,
                            label: Text(l.displayName),
                          ),
                        )
                        .toList(),
                    selected: {currentLang},
                    onSelectionChanged: (set) {
                      ref.read(appLanguageProvider.notifier).state = set.first;
                      updateConfig(cfg.copyWith(language: set.first));
                    },
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 12),

          Card(
            child: Column(
              children: [
                SwitchListTile(
                  title: Text(s.t('hardware_accel')),
                  secondary: const Icon(Icons.bolt),
                  value: cfg.useHardwareAcceleration,
                  onChanged: (v) =>
                      updateConfig(cfg.copyWith(useHardwareAcceleration: v)),
                ),
                const Divider(height: 1),
                SwitchListTile(
                  title: Text(s.t('opt_keep_audio')),
                  value: cfg.keepAudio,
                  onChanged: (v) => updateConfig(cfg.copyWith(keepAudio: v)),
                ),
                SwitchListTile(
                  title: Text(s.t('opt_gen_charts')),
                  value: cfg.generatePositionCharts,
                  onChanged: (v) =>
                      updateConfig(cfg.copyWith(generatePositionCharts: v)),
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          Card(
            child: ExpansionTile(
              title: Text(s.t('overlay_options')),
              initiallyExpanded: true,
              children: [
                SwitchListTile(
                  title: Text(s.t('opt_skeletons')),
                  value: cfg.showSkeletons,
                  onChanged: (v) =>
                      updateConfig(cfg.copyWith(showSkeletons: v)),
                ),
                SwitchListTile(
                  title: Text(s.t('opt_player_traj')),
                  value: cfg.showPlayerTrajectories,
                  onChanged: (v) =>
                      updateConfig(cfg.copyWith(showPlayerTrajectories: v)),
                ),
                SwitchListTile(
                  title: Text(s.t('opt_shuttle_traj')),
                  value: cfg.showShuttlecockTrajectory,
                  onChanged: (v) =>
                      updateConfig(cfg.copyWith(showShuttlecockTrajectory: v)),
                ),
                SwitchListTile(
                  title: Text(s.t('opt_court_traj')),
                  value: cfg.showCourtTrajectory,
                  onChanged: (v) =>
                      updateConfig(cfg.copyWith(showCourtTrajectory: v)),
                ),
                SwitchListTile(
                  title: Text(s.t('opt_player_stats')),
                  value: cfg.showPlayerStats,
                  onChanged: (v) =>
                      updateConfig(cfg.copyWith(showPlayerStats: v)),
                ),
                SwitchListTile(
                  title: Text(s.t('opt_shot_speed_box')),
                  value: cfg.showShotSpeedBox,
                  onChanged: (v) =>
                      updateConfig(cfg.copyWith(showShotSpeedBox: v)),
                ),
                SwitchListTile(
                  title: Text(s.t('opt_pose_roi')),
                  value: cfg.showPoseRoi,
                  onChanged: (v) => updateConfig(cfg.copyWith(showPoseRoi: v)),
                ),
              ],
            ),
          ),

          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: () {
              ref.read(pipelineControllerProvider.notifier).reset();
              context.push('/analysis-progress');
              ref
                  .read(pipelineControllerProvider.notifier)
                  .startOfflineAnalysis();
            },
            icon: const Icon(Icons.play_arrow_rounded),
            label: Text(s.t('start_analysis')),
          ),
        ],
      ),
    );
  }
}
