import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../data/media/android_media_processor.dart';
import '../providers/app_providers.dart';

/// 成果导出与分享页（支持一键保存 MP4/PNG 到手机相册 + 复制 JSONL/Metadata 路径）。
class DataExportScreen extends ConsumerWidget {
  const DataExportScreen({super.key});

  Future<void> _exportItem(
    BuildContext context,
    WidgetRef ref,
    String label,
    String path, {
    bool? saveAsGalleryVideo,
  }) async {
    final media = ref.read(mediaProcessorProvider);
    if (saveAsGalleryVideo != null && media is AndroidMediaProcessor) {
      try {
        final saved = await media.saveToPublicGallery(
          path,
          isVideo: saveAsGalleryVideo,
        );
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('$label: $saved')),
          );
        }
        return;
      } catch (_) {}
    }

    Clipboard.setData(ClipboardData(text: path));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$label: $path')),
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStringsProvider);
    final result = ref.watch(activeResultProvider);

    return Scaffold(
      appBar: AppBar(title: Text(s.t('export_title'))),
      body: result == null
          ? const Center(child: Text('No result available to export.'))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _ExportTile(
                  icon: Icons.movie_creation_outlined,
                  actionIcon: Icons.save_alt_rounded,
                  title: s.t('export_video'),
                  path: result.annotatedVideoPath,
                  onTap: (p) => _exportItem(
                    context,
                    ref,
                    s.t('export_success'),
                    p,
                    saveAsGalleryVideo: true,
                  ),
                ),
                _ExportTile(
                  icon: Icons.local_fire_department_outlined,
                  actionIcon: Icons.save_alt_rounded,
                  title: s.t('export_heatmap_png'),
                  path: result.heatmapPath,
                  onTap: (p) => _exportItem(
                    context,
                    ref,
                    s.t('export_success'),
                    p,
                    saveAsGalleryVideo: false,
                  ),
                ),
                _ExportTile(
                  icon: Icons.scatter_plot_outlined,
                  actionIcon: Icons.save_alt_rounded,
                  title: s.t('export_scatter_png'),
                  path: result.scatterPath,
                  onTap: (p) => _exportItem(
                    context,
                    ref,
                    s.t('export_success'),
                    p,
                    saveAsGalleryVideo: false,
                  ),
                ),
                _ExportTile(
                  icon: Icons.radar_outlined,
                  actionIcon: Icons.save_alt_rounded,
                  title: s.t('export_shuttle_landing_png'),
                  path: result.shuttleLandingPath,
                  onTap: (p) => _exportItem(
                    context,
                    ref,
                    s.t('export_success'),
                    p,
                    saveAsGalleryVideo: false,
                  ),
                ),
                _ExportTile(
                  icon: Icons.grid_on_rounded,
                  actionIcon: Icons.save_alt_rounded,
                  title: s.t('export_landing_zones_png'),
                  path: result.landingZonesPath,
                  onTap: (p) => _exportItem(
                    context,
                    ref,
                    s.t('export_success'),
                    p,
                    saveAsGalleryVideo: false,
                  ),
                ),
                _ExportTile(
                  icon: Icons.sports_tennis_outlined,
                  actionIcon: Icons.save_alt_rounded,
                  title: s.t('export_hit_points_png'),
                  path: result.hitPointsPath,
                  onTap: (p) => _exportItem(
                    context,
                    ref,
                    s.t('export_success'),
                    p,
                    saveAsGalleryVideo: false,
                  ),
                ),
                _ExportTile(
                  icon: Icons.accessibility_new_outlined,
                  actionIcon: Icons.save_alt_rounded,
                  title: s.t('export_hit_positions_png'),
                  path: result.playerHitPositionsPath,
                  onTap: (p) => _exportItem(
                    context,
                    ref,
                    s.t('export_success'),
                    p,
                    saveAsGalleryVideo: false,
                  ),
                ),
                _ExportTile(
                  icon: Icons.bolt_rounded,
                  actionIcon: Icons.save_alt_rounded,
                  title: s.t('export_shuttle_speed_png'),
                  path: result.shuttleSpeedPath,
                  onTap: (p) => _exportItem(
                    context,
                    ref,
                    s.t('export_success'),
                    p,
                    saveAsGalleryVideo: false,
                  ),
                ),
                _ExportTile(
                  icon: Icons.threed_rotation_outlined,
                  actionIcon: Icons.save_alt_rounded,
                  title: s.t('export_3d_elevation_png'),
                  path: result.shuttleElevation3DPath,
                  onTap: (p) => _exportItem(
                    context,
                    ref,
                    s.t('export_success'),
                    p,
                    saveAsGalleryVideo: false,
                  ),
                ),
                _ExportTile(
                  icon: Icons.insights_outlined,
                  actionIcon: Icons.copy_rounded,
                  title: s.t('export_shot_analytics_json'),
                  path: result.shotAnalyticsPath,
                  onTap: (p) => _exportItem(
                    context,
                    ref,
                    s.t('export_success'),
                    p,
                  ),
                ),
                _ExportTile(
                  icon: Icons.data_object,
                  actionIcon: Icons.copy_rounded,
                  title: s.t('export_jsonl'),
                  path: result.detectionsPath,
                  onTap: (p) => _exportItem(
                    context,
                    ref,
                    s.t('export_success'),
                    p,
                  ),
                ),
                _ExportTile(
                  icon: Icons.description_outlined,
                  actionIcon: Icons.copy_rounded,
                  title: s.t('export_metadata'),
                  path: result.metadataPath,
                  onTap: (p) => _exportItem(
                    context,
                    ref,
                    s.t('export_success'),
                    p,
                  ),
                ),
                const SizedBox(height: 16),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.verified_user_outlined,
                          color: AppColors.courtGreen,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            s.t('privacy_note'),
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

class _ExportTile extends StatelessWidget {
  const _ExportTile({
    required this.icon,
    required this.actionIcon,
    required this.title,
    required this.path,
    required this.onTap,
  });

  final IconData icon;
  final IconData actionIcon;
  final String title;
  final String? path;
  final void Function(String path) onTap;

  @override
  Widget build(BuildContext context) {
    final exists = path != null && path!.isNotEmpty && File(path!).existsSync();
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        leading: Icon(
          icon,
          color: exists ? AppColors.courtGreen : Colors.white38,
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(
          exists ? path! : 'Not generated yet',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: IconButton(
          icon: Icon(actionIcon),
          onPressed: exists ? () => onTap(path!) : null,
        ),
      ),
    );
  }
}
