import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../domain/algorithms/court_mapper.dart';
import '../../domain/models/court_models.dart';
import '../../domain/models/point2d.dart';
import '../providers/app_providers.dart';
import '../widgets/court_overlay_painter.dart';

/// 球场角点标注页：
/// - 一键调用 [CourtAutoDetector] 自动识别球场四角
/// - 支持双指缩放平移 + 触摸点击 4 个角点（左上→右上→右下→左下）精确微调
/// - 实时预览绿色标准球场 13 条投影线 + 蓝色姿态检测 ROI
class CourtAnnotationScreen extends ConsumerStatefulWidget {
  const CourtAnnotationScreen({super.key});

  @override
  ConsumerState<CourtAnnotationScreen> createState() =>
      _CourtAnnotationScreenState();
}

class _CourtAnnotationScreenState extends ConsumerState<CourtAnnotationScreen> {
  final List<Point2D> _corners = [];
  Rect2D? _roi;
  int? _midHeight;
  bool _detecting = false;
  String? _feedback;

  @override
  void initState() {
    super.initState();
    final existing = ref.read(workflowDraftProvider).courtAnnotation;
    if (existing != null) {
      _corners.addAll(existing.corners.asList);
      _roi = existing.roi;
      _midHeight = existing.midHeight;
    }
  }

  Future<void> _runAutoDetect() async {
    final frame = ref.read(workflowDraftProvider).templateFrame;
    if (frame == null) return;
    setState(() {
      _detecting = true;
      _feedback = null;
    });

    final detector = ref.read(courtAutoDetectorProvider);
    final res = await detector.detectCourt(frame);
    final s = ref.read(appStringsProvider);

    if (!mounted) return;
    setState(() {
      _detecting = false;
      if (res.isSuccess) {
        _corners
          ..clear()
          ..addAll(res.corners!.asList);
        _roi = res.roi;
        _midHeight = res.midHeight;
        _feedback =
            '${s.t('auto_detect_success')} (score=${res.score?.toStringAsFixed(1)})';
      } else {
        _feedback = s.t('auto_detect_failed');
      }
    });
  }

  void _onTapTemplate(TapDownDetails details, BoxConstraints constraints) {
    final frame = ref.read(workflowDraftProvider).templateFrame;
    if (frame == null) return;

    final sx = frame.width / constraints.maxWidth;
    final sy = frame.height / constraints.maxHeight;
    final pt = Point2D(
      (details.localPosition.dx * sx).clamp(0.0, frame.width - 1.0),
      (details.localPosition.dy * sy).clamp(0.0, frame.height - 1.0),
    );

    setState(() {
      if (_corners.length >= 4) {
        // 已有 4 点时，点击将微调距离最近的那个角点，方便精细校准
        var nearestIdx = 0;
        var minDist = double.infinity;
        for (var i = 0; i < 4; i++) {
          final d = _corners[i].distanceTo(pt);
          if (d < minDist) {
            minDist = d;
            nearestIdx = i;
          }
        }
        _corners[nearestIdx] = pt;
      } else {
        _corners.add(pt);
      }

      if (_corners.length == 4) {
        final cc = CourtCorners.fromList(_corners);
        _roi = CourtMapper.computeExpandedRoi(cc, frame.width, frame.height);
        _midHeight = CourtMapper(cc).midHeight;
      }
    });
  }

  void _confirmAndProceed() {
    final frame = ref.read(workflowDraftProvider).templateFrame;
    if (frame == null || _corners.length != 4 || _roi == null) return;

    final cc = CourtCorners.fromList(_corners);
    final annotation = CourtAnnotation(
      corners: cc,
      roi: _roi!,
      midHeight: _midHeight ?? CourtMapper(cc).midHeight,
      imageWidth: frame.width,
      imageHeight: frame.height,
    );

    ref.read(workflowDraftProvider.notifier).state =
        ref.read(workflowDraftProvider).copyWith(courtAnnotation: annotation);
    context.push('/analysis-config');
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStringsProvider);
    final draft = ref.watch(workflowDraftProvider);
    final frame = draft.templateFrame;
    final previewBytes = draft.templatePreviewBytes;

    return Scaffold(
      appBar: AppBar(title: Text(s.t('court_annotation_title'))),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: _detecting ? null : _runAutoDetect,
                    icon: const Icon(Icons.auto_fix_high),
                    label: Text(s.t('auto_detect_court')),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton.icon(
                  onPressed: () {
                    setState(() {
                      _corners.clear();
                      _roi = null;
                      _midHeight = null;
                      _feedback = null;
                    });
                  },
                  icon: const Icon(Icons.restart_alt),
                  label: Text(s.t('reset_corners')),
                ),
              ],
            ),
          ),
          if (_detecting) const LinearProgressIndicator(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Text(
              _feedback ??
                  (_corners.length == 4
                      ? s.t('corner_ready')
                      : '${s.t('corner_hint')} (${_corners.length}/4)'),
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: Colors.white70),
            ),
          ),
          Expanded(
            child: (frame == null || previewBytes == null)
                ? const Center(child: Text('No template frame loaded'))
                : InteractiveViewer(
                    minScale: 1.0,
                    maxScale: 5.0,
                    child: Center(
                      child: AspectRatio(
                        aspectRatio: frame.width / frame.height,
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            return GestureDetector(
                              onTapDown: (d) => _onTapTemplate(d, constraints),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  Image.memory(
                                    Uint8List.fromList(previewBytes),
                                    fit: BoxFit.fill,
                                  ),
                                  CustomPaint(
                                    painter: CourtOverlayPainter(
                                      sourceWidth: frame.width.toDouble(),
                                      sourceHeight: frame.height.toDouble(),
                                      corners: _corners,
                                      roi: _roi,
                                      showCourtLines: true,
                                      showCornerHandles: true,
                                      showPoseRoi: true,
                                      showSkeletons: false,
                                      showPlayerTrajectories: false,
                                      showShuttlecockTrajectory: false,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _corners.length == 4 ? _confirmAndProceed : null,
                  icon: const Icon(Icons.check_circle_outline),
                  label: Text(s.t('apply_corners')),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
