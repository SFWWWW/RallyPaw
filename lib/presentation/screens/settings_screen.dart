import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/i18n/app_strings.dart';
import '../../core/theme/app_theme.dart';
import '../../domain/interfaces/model_asset_repository.dart';
import '../providers/app_providers.dart';

/// 设置与模型资产管理页（中/英/日即时切换、深浅主题、方案A+方案B模型管理、缓存清理）。
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final Map<String, ModelDownloadProgress> _downloads = {};

  void _startPlanBDownload(String modelId) {
    final repo = ref.read(modelAssetRepoProvider);
    repo.downloadModel(modelId).listen((progress) {
      if (!mounted) return;
      setState(() => _downloads[modelId] = progress);
      if (progress.status == 'completed') {
        ref.invalidate(modelListProvider);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStringsProvider);
    final lang = ref.watch(appLanguageProvider);
    final themeMode = ref.watch(themeModeProvider);
    final modelsAsync = ref.watch(modelListProvider);

    return Scaffold(
      appBar: AppBar(title: Text(s.t('settings_title'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // 语言与主题
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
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
                    selected: {lang},
                    onSelectionChanged: (set) {
                      ref.read(appLanguageProvider.notifier).state = set.first;
                    },
                  ),
                  const SizedBox(height: 16),
                  Text(
                    s.t('theme_setting'),
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<ThemeMode>(
                    segments: [
                      ButtonSegment(
                        value: ThemeMode.dark,
                        label: Text(s.t('theme_dark').split('（').first),
                      ),
                      ButtonSegment(
                        value: ThemeMode.light,
                        label: Text(s.t('theme_light')),
                      ),
                      ButtonSegment(
                        value: ThemeMode.system,
                        label: Text(s.t('theme_system')),
                      ),
                    ],
                    selected: {themeMode},
                    onSelectionChanged: (set) {
                      ref.read(themeModeProvider.notifier).state = set.first;
                    },
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 14),

          // 模型资产管理（方案 A 内置 + 方案 B 云端扩展）
          Text(
            s.t('model_management'),
            style: Theme.of(context)
                .textTheme
                .titleSmall
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          modelsAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text('$e'),
              ),
            ),
            data: (models) => Column(
              children: models.map((m) {
                final dl = _downloads[m.id];
                return Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: Icon(
                      m.bundled
                          ? Icons.inventory_2_outlined
                          : Icons.cloud_download_outlined,
                      color: m.bundled
                          ? AppColors.courtGreen
                          : AppColors.lowerPlayerBlue,
                    ),
                    title: Text(
                      m.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${m.family} · ${m.tier.id} · ${m.sizeMb.toStringAsFixed(1)} MB · '
                          '${m.bundled ? s.t('model_bundled') : s.t('model_not_downloaded')}',
                          style: const TextStyle(fontSize: 11),
                        ),
                        if (dl != null && dl.status == 'downloading')
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: LinearProgressIndicator(value: dl.progress),
                          ),
                        if (dl != null && dl.error != null)
                          Text(
                            dl.error!,
                            style: const TextStyle(
                              color: Colors.redAccent,
                              fontSize: 11,
                            ),
                          ),
                      ],
                    ),
                    trailing: m.bundled
                        ? const Icon(Icons.check_circle,
                            color: AppColors.courtGreen)
                        : OutlinedButton(
                            onPressed: () => _startPlanBDownload(m.id),
                            child: Text(s.t('download')),
                          ),
                  ),
                );
              }).toList(),
            ),
          ),

          const SizedBox(height: 14),

          OutlinedButton.icon(
            onPressed: () async {
              await ref.read(modelAssetRepoProvider).clearDownloadedModels();
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(s.t('cache_cleared'))),
                );
              }
            },
            icon: const Icon(Icons.cleaning_services_outlined),
            label: Text(s.t('clear_cache')),
          ),

          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                s.t('privacy_note'),
                style: const TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
