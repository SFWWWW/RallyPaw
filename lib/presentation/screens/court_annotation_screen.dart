import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/i18n/app_strings.dart';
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

  int? _editingCornerIndex;
  double _nudgeStepPx = 1.0;
  TapDownDetails? _pendingTapDown;
  Offset? _lastDoubleTapLocalPos;
  Timer? _nudgeRepeatTimer;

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

  @override
  void dispose() {
    _nudgeRepeatTimer?.cancel();
    super.dispose();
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

  void _recomputeProjectionFromCorners(int frameWidth, int frameHeight) {
    if (_corners.length == 4) {
      final cc = CourtCorners.fromList(_corners);
      _roi = CourtMapper.computeExpandedRoi(cc, frameWidth, frameHeight);
      _midHeight = CourtMapper(cc).midHeight;
    }
  }

  void _onTapTemplate(TapDownDetails details, BoxConstraints constraints) {
    // 处于底部微调模式时屏蔽画布单点，避免手指误碰导致角点偏移
    if (_editingCornerIndex != null) return;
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

      _recomputeProjectionFromCorners(frame.width, frame.height);
    });
  }

  void _onDoubleTapTemplate(BoxConstraints constraints) {
    final frame = ref.read(workflowDraftProvider).templateFrame;
    final localPos = _lastDoubleTapLocalPos;
    if (frame == null || _corners.isEmpty || localPos == null) return;

    final invSx = constraints.maxWidth / frame.width;
    final invSy = constraints.maxHeight / frame.height;
    var nearestIdx = 0;
    var minScreenDist = double.infinity;
    for (var i = 0; i < _corners.length; i++) {
      final cornerScreen = Offset(_corners[i].x * invSx, _corners[i].y * invSy);
      final d = (cornerScreen - localPos).distance;
      if (d < minScreenDist) {
        minScreenDist = d;
        nearestIdx = i;
      }
    }

    if (minScreenDist <= 48.0 || _corners.length == 4) {
      setState(() {
        _editingCornerIndex = nearestIdx;
      });
    }
  }

  void _nudgeCorner(double dx, double dy) {
    final idx = _editingCornerIndex;
    final frame = ref.read(workflowDraftProvider).templateFrame;
    if (idx == null || frame == null || idx < 0 || idx >= _corners.length) {
      return;
    }
    setState(() {
      final cur = _corners[idx];
      _corners[idx] = Point2D(
        (cur.x + dx * _nudgeStepPx).clamp(0.0, frame.width - 1.0),
        (cur.y + dy * _nudgeStepPx).clamp(0.0, frame.height - 1.0),
      );
      _recomputeProjectionFromCorners(frame.width, frame.height);
    });
  }

  void _startContinuousNudge(double dx, double dy) {
    _nudgeCorner(dx, dy);
    _nudgeRepeatTimer?.cancel();
    _nudgeRepeatTimer = Timer.periodic(
      const Duration(milliseconds: 70),
      (_) => _nudgeCorner(dx, dy),
    );
  }

  void _stopContinuousNudge() {
    _nudgeRepeatTimer?.cancel();
    _nudgeRepeatTimer = null;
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
                    _stopContinuousNudge();
                    setState(() {
                      _corners.clear();
                      _roi = null;
                      _midHeight = null;
                      _feedback = null;
                      _editingCornerIndex = null;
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
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _feedback ??
                      (_corners.length == 4
                          ? s.t('corner_ready')
                          : '${s.t('corner_hint')} (${_corners.length}/4)'),
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: Colors.white70),
                ),
                if (_corners.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      s.t('corner_double_tap_hint'),
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: const Color(0xFFFFD54F), fontSize: 11),
                    ),
                  ),
              ],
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
                              onTapDown: (d) => _pendingTapDown = d,
                              onTap: () {
                                final d = _pendingTapDown;
                                _pendingTapDown = null;
                                if (d != null) {
                                  _onTapTemplate(d, constraints);
                                }
                              },
                              onDoubleTapDown: (d) =>
                                  _lastDoubleTapLocalPos = d.localPosition,
                              onDoubleTap: () =>
                                  _onDoubleTapTemplate(constraints),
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
                                      activeCornerIndex: _editingCornerIndex,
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
            child: _editingCornerIndex != null &&
                    _editingCornerIndex! < _corners.length
                ? _buildCornerNudgePanel(s)
                : Padding(
                    padding: const EdgeInsets.all(16),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed:
                            _corners.length == 4 ? _confirmAndProceed : null,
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

  Widget _buildCornerNudgePanel(AppStrings s) {
    final idx = _editingCornerIndex!;
    final pt = _corners[idx];
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: const Color(0xFF192027),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: const Color(0xFFFFD54F).withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(
                Icons.my_location,
                size: 16,
                color: Color(0xFFFFD54F),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${s.t('corner_nudge_title')} #${idx + 1} (${pt.x.round()}, ${pt.y.round()})',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFFFFD54F),
                  ),
                ),
              ),
              ActionChip(
                visualDensity: VisualDensity.compact,
                label: Text(
                  '${_nudgeStepPx.round()}px',
                  style: const TextStyle(fontSize: 11),
                ),
                onPressed: () {
                  setState(() {
                    _nudgeStepPx = _nudgeStepPx == 1.0 ? 5.0 : 1.0;
                  });
                },
              ),
              const SizedBox(width: 6),
              FilledButton.tonalIcon(
                onPressed: () {
                  _stopContinuousNudge();
                  setState(() => _editingCornerIndex = null);
                },
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                icon: const Icon(Icons.check, size: 16),
                label: Text(s.t('corner_nudge_done')),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < _corners.length; i++) ...[
                        if (i > 0) const SizedBox(width: 4),
                        ChoiceChip(
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          label: Text(
                            '${i + 1}',
                            style: const TextStyle(fontSize: 11),
                          ),
                          selected: idx == i,
                          onSelected: (_) =>
                              setState(() => _editingCornerIndex = i),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
              const Spacer(),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _ArrowNudgeButton(
                    icon: Icons.keyboard_arrow_up,
                    tooltip: 'Up',
                    onTapDown: () => _startContinuousNudge(0, -1),
                    onTapEnd: _stopContinuousNudge,
                  ),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _ArrowNudgeButton(
                        icon: Icons.keyboard_arrow_left,
                        tooltip: 'Left',
                        onTapDown: () => _startContinuousNudge(-1, 0),
                        onTapEnd: _stopContinuousNudge,
                      ),
                      const SizedBox(width: 6),
                      _ArrowNudgeButton(
                        icon: Icons.keyboard_arrow_down,
                        tooltip: 'Down',
                        onTapDown: () => _startContinuousNudge(0, 1),
                        onTapEnd: _stopContinuousNudge,
                      ),
                      const SizedBox(width: 6),
                      _ArrowNudgeButton(
                        icon: Icons.keyboard_arrow_right,
                        tooltip: 'Right',
                        onTapDown: () => _startContinuousNudge(1, 0),
                        onTapEnd: _stopContinuousNudge,
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ArrowNudgeButton extends StatelessWidget {
  const _ArrowNudgeButton({
    required this.icon,
    required this.tooltip,
    required this.onTapDown,
    required this.onTapEnd,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTapDown;
  final VoidCallback onTapEnd;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: tooltip,
      child: GestureDetector(
        onTapDown: (_) => onTapDown(),
        onTapUp: (_) => onTapEnd(),
        onTapCancel: onTapEnd,
        child: Container(
          width: 48,
          height: 36,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
          ),
          child: Icon(icon, color: Colors.white, size: 22),
        ),
      ),
    );
  }
}
