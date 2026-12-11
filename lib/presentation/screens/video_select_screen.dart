import '../../platform/io.dart';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;

import '../../core/theme/app_theme.dart';
import '../../data/media/ffmpeg_media_processor.dart';
import '../providers/app_providers.dart';

/// 视频选择与模板帧选取页（支持导入视频、相机录制、滑动截取清晰模板帧或相册导入模板图）。
class VideoSelectScreen extends ConsumerStatefulWidget {
  const VideoSelectScreen({super.key});

  @override
  ConsumerState<VideoSelectScreen> createState() => _VideoSelectScreenState();
}

class _VideoSelectScreenState extends ConsumerState<VideoSelectScreen> {
  double _sliderSec = 0.0;
  bool _loading = false;
  String? _statusMsg;

  Future<void> _pickVideoFile() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['mp4', 'mov', 'avi', 'mkv'],
    );
    final path = picked?.files.single.path;
    if (path == null) return;
    await _loadVideo(path);
  }

  Future<void> _recordVideoWithCamera() async {
    try {
      final picker = ImagePicker();
      final xfile = await picker.pickVideo(source: ImageSource.camera);
      if (xfile == null) return;
      await _loadVideo(xfile.path);
    } catch (e) {
      setState(() => _statusMsg = 'Camera unavailable: $e');
    }
  }

  Future<void> _loadVideo(String videoPath) async {
    setState(() {
      _loading = true;
      _statusMsg = null;
    });
    try {
      final media = ref.read(mediaProcessorProvider);
      final meta = await media.probeVideo(videoPath);
      final firstFrame = await media.extractFrameAt(videoPath, 0.0);
      final previewPng = _frameToPngBytes(firstFrame);

      ref.read(workflowDraftProvider.notifier).state =
          ref.read(workflowDraftProvider).copyWith(
                videoPath: videoPath,
                videoMeta: meta,
                templateFrame: firstFrame,
                templatePreviewBytes: previewPng,
              );
      setState(() => _sliderSec = 0.0);
    } catch (e) {
      // 即使桌面未装 ffprobe 或在纯测试模式，也允许先保存路径并提示导入模板图
      ref.read(workflowDraftProvider.notifier).state =
          ref.read(workflowDraftProvider).copyWith(videoPath: videoPath);
      setState(() => _statusMsg = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _extractFrameAt(double sec) async {
    final videoPath = ref.read(workflowDraftProvider).videoPath;
    if (videoPath == null) return;
    setState(() => _loading = true);
    try {
      final media = ref.read(mediaProcessorProvider);
      final frame = await media.extractFrameAt(videoPath, sec);
      final png = _frameToPngBytes(frame);
      ref.read(workflowDraftProvider.notifier).state =
          ref.read(workflowDraftProvider).copyWith(
                templateFrame: frame,
                templatePreviewBytes: png,
              );
    } catch (e) {
      setState(() => _statusMsg = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pickTemplateImage() async {
    final picked = await FilePicker.platform.pickFiles(type: FileType.image);
    final path = picked?.files.single.path;
    if (path == null) return;

    setState(() => _loading = true);
    try {
      final bytes = await File(path).readAsBytes();
      final decoded = img.decodeImage(bytes);
      if (decoded == null) {
        throw StateError('Unable to decode template image');
      }
      final frame = FfmpegMediaProcessor.imageToFrameImage(decoded);
      ref.read(workflowDraftProvider.notifier).state =
          ref.read(workflowDraftProvider).copyWith(
                templateImagePath: path,
                templateFrame: frame,
                templatePreviewBytes: bytes,
              );
    } catch (e) {
      setState(() => _statusMsg = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Uint8List _frameToPngBytes(dynamic frame) {
    final imageObj = img.Image.fromBytes(
      width: frame.width as int,
      height: frame.height as int,
      bytes: (frame.bytes as Uint8List).buffer,
      numChannels: 3,
      order: img.ChannelOrder.rgb,
    );
    return Uint8List.fromList(img.encodePng(imageObj));
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStringsProvider);
    final draft = ref.watch(workflowDraftProvider);
    final maxSec = (draft.videoMeta?.durationSec ?? 0.0).clamp(0.0, 36000.0);

    return Scaffold(
      appBar: AppBar(title: Text(s.t('video_select_title'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _loading ? null : _pickVideoFile,
                  icon: const Icon(Icons.folder_open),
                  label: Text(s.t('import_video')),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _loading ? null : _recordVideoWithCamera,
                  icon: const Icon(Icons.videocam),
                  label: Text(s.t('record_video')),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _loading ? null : _pickTemplateImage,
                  icon: const Icon(Icons.image_outlined),
                  label: Text(s.t('import_template')),
                ),
              ),
            ],
          ),

          if (_loading) ...[
            const SizedBox(height: 16),
            const LinearProgressIndicator(),
          ],

          if (_statusMsg != null) ...[
            const SizedBox(height: 12),
            Text(
              _statusMsg!,
              style: const TextStyle(color: Colors.amberAccent, fontSize: 12),
            ),
          ],

          if (draft.videoPath != null) ...[
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.movie, color: AppColors.courtGreen),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            p.basename(draft.videoPath!),
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                      ],
                    ),
                    if (draft.videoMeta != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        '${draft.videoMeta!.width}×${draft.videoMeta!.height} · '
                        '${draft.videoMeta!.fps.toStringAsFixed(1)} FPS · '
                        '${draft.videoMeta!.durationSec.toStringAsFixed(1)}s '
                        '(${draft.videoMeta!.totalFrames} frames)',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],

          if (draft.templatePreviewBytes != null) ...[
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Image.memory(
                Uint8List.fromList(draft.templatePreviewBytes!),
                fit: BoxFit.contain,
              ),
            ),
            if (maxSec > 0.5) ...[
              const SizedBox(height: 10),
              Text(
                '${s.t('template_slider')} (${_sliderSec.toStringAsFixed(1)}s / ${maxSec.toStringAsFixed(1)}s)',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              Slider(
                value: _sliderSec.clamp(0.0, maxSec),
                min: 0.0,
                max: maxSec,
                onChanged: (v) => setState(() => _sliderSec = v),
                onChangeEnd: _extractFrameAt,
              ),
            ],
          ],

          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: (draft.videoPath != null && draft.templateFrame != null)
                ? () => context.push('/court-annotation')
                : null,
            icon: const Icon(Icons.grid_on),
            label: Text(s.t('next_court_annotation')),
          ),
        ],
      ),
    );
  }
}
