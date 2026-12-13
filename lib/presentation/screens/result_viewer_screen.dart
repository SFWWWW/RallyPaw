import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:video_player/video_player.dart';

import '../../core/theme/app_theme.dart';
import '../../data/media/android_media_processor.dart';
import '../../domain/models/detection_record.dart';
import '../../domain/models/point2d.dart';
import '../../domain/models/shot_analytics.dart';
import '../providers/app_providers.dart';
import '../widgets/court_heatmap_widget.dart';
import '../widgets/court_overlay_painter.dart';
import '../widgets/stats_hud_overlay.dart';
import '../widgets/tactical_charts_widget.dart';
import '../widgets/tactical_comparison_cards.dart';

/// 结果查看页（真实 H.264 标注视频播放器 + 动态轨迹图层检查 + 热力图 + 散点图 + 分回合统计）。
class ResultViewerScreen extends ConsumerStatefulWidget {
  const ResultViewerScreen({super.key});

  @override
  ConsumerState<ResultViewerScreen> createState() => _ResultViewerScreenState();
}

class _ResultViewerScreenState extends ConsumerState<ResultViewerScreen> {
  // 动态轨迹检查器独立开关
  bool _showSkeletons = true;
  bool _showPlayerTraj = true;
  bool _showShuttleTraj = true;
  bool _showCourtLines = true;
  bool _showStatsPanel = true;

  int? _selectedRallyId;
  int _playbackIdx = 0;

  VideoPlayerController? _videoController;
  String? _loadedVideoPath;
  bool _videoInitFailed = false;
  bool _showCanvasInspector = false;

  @override
  void dispose() {
    _videoController?.dispose();
    super.dispose();
  }

  void _ensureVideoLoaded(String? path) {
    if (path == null || path.isEmpty || path == _loadedVideoPath) return;
    if (!File(path).existsSync()) return;

    _loadedVideoPath = path;
    _videoInitFailed = false;
    _videoController?.dispose();
    final ctrl = VideoPlayerController.file(File(path));
    _videoController = ctrl;
    ctrl.initialize().then((_) {
      if (!mounted) return;
      ctrl.setLooping(true);
      ctrl.addListener(() {
        if (mounted) setState(() {});
      });
      setState(() {});
    }).catchError((_) {
      if (mounted) setState(() => _videoInitFailed = true);
    });
  }

  Future<void> _saveVideoToGallery(String path) async {
    final media = ref.read(mediaProcessorProvider);
    if (media is AndroidMediaProcessor) {
      try {
        final dst = await media.saveToPublicGallery(path, isVideo: true);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('已保存至手机相册: $dst')),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('保存失败: $e')),
          );
        }
      }
    }
  }

  String _fmtDuration(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStringsProvider);
    final result = ref.watch(activeResultProvider);

    if (result == null) {
      return Scaffold(
        appBar: AppBar(title: Text(s.t('result_title'))),
        body: const Center(child: Text('No analysis result loaded.')),
      );
    }

    _ensureVideoLoaded(result.annotatedVideoPath);

    final filteredRecords = _selectedRallyId == null
        ? result.records
        : result.records
            .where((r) => r.rallyId == _selectedRallyId)
            .toList(growable: false);

    final upperPts = filteredRecords
        .where((r) => r.upperPlayer.court != null)
        .map((r) => r.upperPlayer.court!)
        .toList(growable: false);
    final lowerPts = filteredRecords
        .where((r) => r.lowerPlayer.court != null)
        .map((r) => r.lowerPlayer.court!)
        .toList(growable: false);

    final maxIdx = result.records.isEmpty ? 0 : result.records.length - 1;
    final clampedIdx = _playbackIdx.clamp(0, maxIdx);
    final filteredShots = result.shotAnalytics.filterByRally(_selectedRallyId);

    return DefaultTabController(
      length: 7,
      child: Scaffold(
        appBar: AppBar(
          title: Text(s.t('result_title')),
          actions: [
            IconButton(
              tooltip: s.t('export_data'),
              onPressed: () => context.push('/data-export'),
              icon: const Icon(Icons.ios_share_rounded),
            ),
          ],
          bottom: TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [
              Tab(
                icon: const Icon(Icons.play_circle_outline),
                text: s.t('tab_video'),
              ),
              Tab(
                icon: const Icon(Icons.local_fire_department_outlined),
                text: s.t('tab_heatmap'),
              ),
              Tab(
                icon: const Icon(Icons.scatter_plot_outlined),
                text: s.t('tab_scatter'),
              ),
              Tab(
                icon: const Icon(Icons.radar_outlined),
                text: s.t('tab_shuttle_landing'),
              ),
              Tab(
                icon: const Icon(Icons.sports_tennis_outlined),
                text: s.t('tab_hit_points'),
              ),
              Tab(
                icon: const Icon(Icons.accessibility_new_outlined),
                text: s.t('tab_hit_positions'),
              ),
              Tab(
                icon: const Icon(Icons.table_chart_outlined),
                text: s.t('tab_stats'),
              ),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _buildVideoPlaybackTab(context, result, clampedIdx, maxIdx),
            _buildChartTab(
              context,
              mode: CourtChartMode.heatmap,
              title: s.t('heatmap_title'),
              upperPts: upperPts,
              lowerPts: lowerPts,
              rallies: result.rallies,
            ),
            _buildChartTab(
              context,
              mode: CourtChartMode.scatter,
              title: s.t('scatter_title'),
              upperPts: upperPts,
              lowerPts: lowerPts,
              rallies: result.rallies,
            ),
            _buildTacticalChartTab(
              context,
              type: TacticalChartType.shuttleLandingTrajectory,
              analytics: filteredShots,
              rallies: result.rallies,
            ),
            _buildTacticalChartTab(
              context,
              type: TacticalChartType.hitPoints,
              analytics: filteredShots,
              rallies: result.rallies,
            ),
            _buildTacticalChartTab(
              context,
              type: TacticalChartType.playerHitPositions,
              analytics: filteredShots,
              rallies: result.rallies,
            ),
            _buildStatsTab(context, result, filteredShots),
          ],
        ),
      ),
    );
  }

  Widget _buildVideoPlaybackTab(
    BuildContext context,
    dynamic result,
    int clampedIdx,
    int maxIdx,
  ) {
    final s = ref.watch(appStringsProvider);
    final hasMp4 = result.annotatedVideoPath != null &&
        File(result.annotatedVideoPath as String).existsSync();
    final ctrl = _videoController;
    final ready = hasMp4 &&
        ctrl != null &&
        ctrl.value.isInitialized &&
        !_videoInitFailed;

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        if (hasMp4 && !_showCanvasInspector) ...[
          AspectRatio(
            aspectRatio: ready ? ctrl.value.aspectRatio : 16 / 9,
            child: Container(
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.darkBorder),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: ready
                    ? Stack(
                        alignment: Alignment.center,
                        children: [
                          VideoPlayer(ctrl),
                          GestureDetector(
                            onTap: () {
                              ctrl.value.isPlaying ? ctrl.pause() : ctrl.play();
                              setState(() {});
                            },
                            child: AnimatedOpacity(
                              opacity: ctrl.value.isPlaying ? 0.0 : 1.0,
                              duration: const Duration(milliseconds: 200),
                              child: Container(
                                padding: const EdgeInsets.all(14),
                                decoration: const BoxDecoration(
                                  color: Colors.black54,
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(
                                  Icons.play_arrow_rounded,
                                  color: Colors.white,
                                  size: 42,
                                ),
                              ),
                            ),
                          ),
                        ],
                      )
                    : const Center(child: CircularProgressIndicator()),
              ),
            ),
          ),
          if (ready) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                IconButton(
                  icon: Icon(
                    ctrl.value.isPlaying
                        ? Icons.pause_circle_filled
                        : Icons.play_circle_fill,
                    color: AppColors.courtGreen,
                    size: 32,
                  ),
                  onPressed: () {
                    ctrl.value.isPlaying ? ctrl.pause() : ctrl.play();
                    setState(() {});
                  },
                ),
                Text(
                  _fmtDuration(ctrl.value.position),
                  style: const TextStyle(fontSize: 12),
                ),
                Expanded(
                  child: Slider(
                    value: ctrl.value.position.inMilliseconds
                        .toDouble()
                        .clamp(0.0, ctrl.value.duration.inMilliseconds.toDouble().clamp(1.0, double.infinity)),
                    min: 0.0,
                    max: ctrl.value.duration.inMilliseconds
                        .toDouble()
                        .clamp(1.0, double.infinity),
                    onChanged: (ms) {
                      ctrl.seekTo(Duration(milliseconds: ms.round()));
                    },
                  ),
                ),
                Text(
                  _fmtDuration(ctrl.value.duration),
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: () =>
                      _saveVideoToGallery(result.annotatedVideoPath as String),
                  icon: const Icon(Icons.save_alt_rounded),
                  label: const Text('保存标注视频到相册'),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () => setState(() => _showCanvasInspector = true),
                icon: const Icon(Icons.layers_outlined),
                label: const Text('轨迹图层'),
              ),
            ],
          ),
        ] else ...[
          if (hasMp4)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => setState(() => _showCanvasInspector = false),
                icon: const Icon(Icons.movie_outlined),
                label: const Text('返回标注视频播放'),
              ),
            ),
          _buildCanvasInspector(context, result, clampedIdx, maxIdx, s),
        ],
      ],
    );
  }

  Widget _buildCanvasInspector(
    BuildContext context,
    dynamic result,
    int clampedIdx,
    int maxIdx,
    dynamic s,
  ) {
    final records = result.records as List<DetectionRecord>;
    final startWindow = (clampedIdx - 30).clamp(0, maxIdx);
    final window = records.isEmpty
        ? const <DetectionRecord>[]
        : records.sublist(startWindow, clampedIdx + 1);

    final shuttleTraj = window
        .where((r) => r.shuttlecockImage != null)
        .map((r) => r.shuttlecockImage!)
        .toList(growable: false);
    final upperImgTraj = window
        .where((r) => r.upperPlayer.image != null)
        .map((r) => r.upperPlayer.image!)
        .toList(growable: false);
    final lowerImgTraj = window
        .where((r) => r.lowerPlayer.image != null)
        .map((r) => r.lowerPlayer.image!)
        .toList(growable: false);
    final upperCourtTraj = window
        .where((r) => r.upperPlayer.court != null)
        .map((r) => r.upperPlayer.court!)
        .toList(growable: false);
    final lowerCourtTraj = window
        .where((r) => r.lowerPlayer.court != null)
        .map((r) => r.lowerPlayer.court!)
        .toList(growable: false);

    final court = result.courtAnnotation;

    return Column(
      children: [
        AspectRatio(
          aspectRatio: 16 / 9,
          child: Container(
            decoration: BoxDecoration(
              color: Colors.black,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.darkBorder),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  CustomPaint(
                    painter: CourtOverlayPainter(
                      sourceWidth: court.imageWidth.toDouble(),
                      sourceHeight: court.imageHeight.toDouble(),
                      corners: court.corners.asList,
                      roi: court.roi,
                      shuttleTrajectory: shuttleTraj,
                      upperImageTrajectory: upperImgTraj,
                      lowerImageTrajectory: lowerImgTraj,
                      upperCourtTrajectory: upperCourtTraj,
                      lowerCourtTrajectory: lowerCourtTraj,
                      showCourtLines: _showCourtLines,
                      showCornerHandles: false,
                      showPoseRoi: false,
                      showSkeletons: _showSkeletons,
                      showPlayerTrajectories: _showPlayerTraj,
                      showShuttlecockTrajectory: _showShuttleTraj,
                      showMiniCourtOverlay: true,
                    ),
                  ),
                  if (_showStatsPanel)
                    Positioned(
                      left: 10,
                      top: 10,
                      child: StatsHudOverlay(
                        snapshot: result.finalStats,
                        strings: s,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        if (maxIdx > 0) ...[
          const SizedBox(height: 8),
          Slider(
            value: clampedIdx.toDouble(),
            min: 0,
            max: maxIdx.toDouble(),
            onChanged: (v) => setState(() => _playbackIdx = v.round()),
          ),
          Text(
            'Frame ${records[clampedIdx].frame} (${(records[clampedIdx].timeSec ?? 0).toStringAsFixed(2)}s)',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilterChip(
              label: Text(s.t('opt_skeletons')),
              selected: _showSkeletons,
              onSelected: (v) => setState(() => _showSkeletons = v),
            ),
            FilterChip(
              label: Text(s.t('opt_player_traj')),
              selected: _showPlayerTraj,
              onSelected: (v) => setState(() => _showPlayerTraj = v),
            ),
            FilterChip(
              label: Text(s.t('opt_shuttle_traj')),
              selected: _showShuttleTraj,
              onSelected: (v) => setState(() => _showShuttleTraj = v),
            ),
            FilterChip(
              label: const Text('Court Lines'),
              selected: _showCourtLines,
              onSelected: (v) => setState(() => _showCourtLines = v),
            ),
            FilterChip(
              label: Text(s.t('opt_player_stats')),
              selected: _showStatsPanel,
              onSelected: (v) => setState(() => _showStatsPanel = v),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildChartTab(
    BuildContext context, {
    required CourtChartMode mode,
    required String title,
    required List<Point2D> upperPts,
    required List<Point2D> lowerPts,
    required List<RallySegmentStats> rallies,
  }) {
    final s = ref.watch(appStringsProvider);
    return Column(
      children: [
        if (rallies.isNotEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Row(
              children: [
                ChoiceChip(
                  label: Text(s.t('all_rallies')),
                  selected: _selectedRallyId == null,
                  onSelected: (_) => setState(() => _selectedRallyId = null),
                ),
                const SizedBox(width: 8),
                ...rallies.map(
                  (r) => Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text('${s.t('rally')} ${r.rallyId}'),
                      selected: _selectedRallyId == r.rallyId,
                      onSelected: (_) =>
                          setState(() => _selectedRallyId = r.rallyId),
                    ),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: CourtPositionChartWidget(
            mode: mode,
            upperPoints: upperPts,
            lowerPoints: lowerPts,
            title: title,
            upperLabel: s.t('upper_player'),
            lowerLabel: s.t('lower_player'),
          ),
        ),
      ],
    );
  }

  Widget _buildTacticalChartTab(
    BuildContext context, {
    required TacticalChartType type,
    required ShotAnalyticsSummary analytics,
    required List<RallySegmentStats> rallies,
  }) {
    final s = ref.watch(appStringsProvider);
    return Column(
      children: [
        if (rallies.isNotEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Row(
              children: [
                ChoiceChip(
                  label: Text(s.t('all_rallies')),
                  selected: _selectedRallyId == null,
                  onSelected: (_) => setState(() => _selectedRallyId = null),
                ),
                const SizedBox(width: 8),
                ...rallies.map(
                  (r) => Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text('${s.t('rally')} ${r.rallyId}'),
                      selected: _selectedRallyId == r.rallyId,
                      onSelected: (_) =>
                          setState(() => _selectedRallyId = r.rallyId),
                    ),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: TacticalCourtChartWidget(
            type: type,
            analytics: analytics,
            strings: s,
          ),
        ),
      ],
    );
  }

  Widget _buildStatsTab(
    BuildContext context,
    dynamic result,
    ShotAnalyticsSummary shots,
  ) {
    final s = ref.watch(appStringsProvider);
    final stats = result.finalStats as MatchMovementSnapshot;
    final rallies = result.rallies as List<RallySegmentStats>;
    final uZones = shots.hitZoneDistribution(PlayerSide.upper);
    final lZones = shots.hitZoneDistribution(PlayerSide.lower);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (rallies.isNotEmpty) ...[
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(
              children: [
                ChoiceChip(
                  label: Text(s.t('all_rallies')),
                  selected: _selectedRallyId == null,
                  onSelected: (_) => setState(() => _selectedRallyId = null),
                ),
                const SizedBox(width: 8),
                ...rallies.map(
                  (r) => Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text('${s.t('rally')} ${r.rallyId}'),
                      selected: _selectedRallyId == r.rallyId,
                      onSelected: (_) =>
                          setState(() => _selectedRallyId = r.rallyId),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.sports_tennis_outlined,
                      color: AppColors.courtGreen,
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      s.t('shot_stats_title'),
                      style: Theme.of(context)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _tacticalStatItem(
                      s.t('kpi_total_hits'),
                      '${shots.totalHits}',
                    ),
                    _tacticalStatItem(
                      s.t('upper_player'),
                      '${shots.upperHitCount}',
                    ),
                    _tacticalStatItem(
                      s.t('lower_player'),
                      '${shots.lowerHitCount}',
                    ),
                    _tacticalStatItem(
                      s.t('legend_in_court'),
                      '${shots.inCourtLandingCount}/${shots.landingPoints.length}',
                    ),
                  ],
                ),
                if (shots.totalHits > 0) ...[
                  const Divider(height: 20),
                  Text(
                    '${s.t('upper_player')} · ${s.t('zone_front')} ${(uZones.front * 100).round()}% / ${s.t('zone_mid')} ${(uZones.mid * 100).round()}% / ${s.t('zone_back')} ${(uZones.back * 100).round()}%',
                    style: const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${s.t('lower_player')} · ${s.t('zone_front')} ${(lZones.front * 100).round()}% / ${s.t('zone_mid')} ${(lZones.mid * 100).round()}% / ${s.t('zone_back')} ${(lZones.back * 100).round()}%',
                    style: const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        // v1.03 四大技战术对比看板（平均击球移动距离 / 移动击球效率 / 球种与发球1~5号区 / 九宫格落点占比）
        TacticalComparisonDashboard(analytics: shots, strings: s),
        const SizedBox(height: 12),
        _PlayerSummaryCard(
          title: s.t('upper_player'),
          color: AppColors.upperPlayerRed,
          stats: stats.upper,
          unitDist: s.t('unit_distance'),
          unitSpeed: s.t('unit_speed'),
          labels: (s.t('total_distance'), s.t('avg_speed'), s.t('max_speed')),
        ),
        const SizedBox(height: 12),
        _PlayerSummaryCard(
          title: s.t('lower_player'),
          color: AppColors.lowerPlayerBlue,
          stats: stats.lower,
          unitDist: s.t('unit_distance'),
          unitSpeed: s.t('unit_speed'),
          labels: (s.t('total_distance'), s.t('avg_speed'), s.t('max_speed')),
        ),
        if (rallies.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            '${s.t('rally')} (${rallies.length})',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          ...rallies.map(
            (r) => Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                title: Text(
                  '${s.t('rally')} #${r.rallyId} (Frames ${r.startFrame}-${r.endFrame})',
                ),
                subtitle: Text(
                  '${s.t('upper_player')}: ${r.upperDistance}m / max ${r.upperMaxSpeed}m/s\n'
                  '${s.t('lower_player')}: ${r.lowerDistance}m / max ${r.lowerMaxSpeed}m/s',
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _tacticalStatItem(String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(color: Colors.white60, fontSize: 11),
        ),
        const SizedBox(height: 4),
        Text(
          value,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
        ),
      ],
    );
  }
}

class _PlayerSummaryCard extends StatelessWidget {
  const _PlayerSummaryCard({
    required this.title,
    required this.color,
    required this.stats,
    required this.unitDist,
    required this.unitSpeed,
    required this.labels,
  });

  final String title;
  final Color color;
  final PlayerMovementStats stats;
  final String unitDist;
  final String unitSpeed;
  final (String, String, String) labels;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 12,
                  height: 12,
                  decoration:
                      BoxDecoration(color: color, shape: BoxShape.circle),
                ),
                const SizedBox(width: 8),
                Text(
                  title,
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _metric(
                  labels.$1,
                  '${stats.matchDistance.toStringAsFixed(2)} $unitDist',
                ),
                _metric(
                  labels.$2,
                  '${stats.matchAvgSpeed.toStringAsFixed(2)} $unitSpeed',
                ),
                _metric(
                  labels.$3,
                  '${stats.matchMaxSpeed.toStringAsFixed(2)} $unitSpeed',
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _metric(String label, String val) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(color: Colors.white60, fontSize: 12),
        ),
        const SizedBox(height: 4),
        Text(
          val,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
        ),
      ],
    );
  }
}
