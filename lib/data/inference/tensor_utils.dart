import 'dart:math' as math;
import 'dart:typed_data';

import '../../domain/models/ball_models.dart';
import '../../domain/models/frame_data.dart';
import '../../domain/models/point2d.dart';
import '../../domain/models/pose_models.dart';

/// Letterbox 预处理结果，用于将模型输出坐标无损逆映射回原图/ROI空间。
class LetterboxTensor {
  const LetterboxTensor({
    required this.nchwData,
    required this.inputWidth,
    required this.inputHeight,
    required this.scale,
    required this.padX,
    required this.padY,
    required this.origWidth,
    required this.origHeight,
  });

  final Float32List nchwData;
  final int inputWidth;
  final int inputHeight;
  final double scale;
  final double padX;
  final double padY;
  final int origWidth;
  final int origHeight;

  Point2D mapToOriginal(double x, double y, {double offsetX = 0, double offsetY = 0}) {
    final ox = ((x - padX) / scale).clamp(0.0, origWidth.toDouble()) + offsetX;
    final oy = ((y - padY) / scale).clamp(0.0, origHeight.toDouble()) + offsetY;
    return Point2D(ox, oy);
  }
}

/// 统一张量前后处理工具（1:1 匹配实测 ONNX 输入输出形状）：
/// - YOLO11-Ball: images [1,3,640,640] -> output0 [1,5,8400]
/// - YOLO26-Pose (NMS-Free): images [1,3,H,W] -> output0 [1,300,57]
/// - YOLO11-Pose (Legacy): images [1,3,640,640] -> output0 [1,56,8400]
/// - RTMPose SimCC: input [1,3,256,192] -> simcc_x [1,17,384], simcc_y [1,17,512]
/// - RTMO: input [1,3,640,640] -> dets [1,N,5], keypoints [1,N,17,3]
class TensorUtils {
  TensorUtils._();

  /// 裁剪 ROI 区域（若 roi 为 null 则返回原图）。
  static (FrameImage crop, double offsetX, double offsetY) cropRoi(
    FrameImage src,
    Rect2D? roi,
  ) {
    if (roi == null) return (src, 0.0, 0.0);
    final x1 = roi.x1.floor().clamp(0, src.width - 1);
    final y1 = roi.y1.floor().clamp(0, src.height - 1);
    final x2 = roi.x2.ceil().clamp(x1 + 1, src.width);
    final y2 = roi.y2.ceil().clamp(y1 + 1, src.height);
    final w = x2 - x1;
    final h = y2 - y1;
    final ch = src.channels;
    final out = Uint8List(w * h * ch);

    for (var y = 0; y < h; y++) {
      final srcRowStart = ((y1 + y) * src.width + x1) * ch;
      final dstRowStart = y * w * ch;
      out.setRange(dstRowStart, dstRowStart + w * ch, src.bytes, srcRowStart);
    }

    return (
      FrameImage(width: w, height: h, bytes: out, format: src.format),
      x1.toDouble(),
      y1.toDouble(),
    );
  }

  /// YOLO 系列 Letterbox 预处理：保持宽高比缩放、114 灰边填充、RGB 0..1 归一化为 NCHW。
  static LetterboxTensor preprocessYoloLetterbox(
    FrameImage src, {
    int targetWidth = 640,
    int targetHeight = 640,
    bool bgrOrder = false,
    bool normalize01 = true,
    bool centerPad = true,
  }) {
    final scale = math.min(
      targetWidth / src.width,
      targetHeight / src.height,
    );
    final newW = (src.width * scale).round().clamp(1, targetWidth);
    final newH = (src.height * scale).round().clamp(1, targetHeight);
    final padX = centerPad ? ((targetWidth - newW) / 2.0).floorToDouble() : 0.0;
    final padY = centerPad ? ((targetHeight - newH) / 2.0).floorToDouble() : 0.0;

    final plane = targetWidth * targetHeight;
    final data = Float32List(3 * plane);
    final fillVal = normalize01 ? (114.0 / 255.0) : 114.0;
    data.fillRange(0, data.length, fillVal);

    final ch = src.channels;
    final isSrcBgr = src.format == FramePixelFormat.bgr888;
    final inv255 = normalize01 ? (1.0 / 255.0) : 1.0;

    for (var dy = 0; dy < newH; dy++) {
      final sy = ((dy + 0.5) / scale - 0.5).clamp(0.0, (src.height - 1).toDouble());
      final y0 = sy.floor();
      final y1 = math.min(y0 + 1, src.height - 1);
      final fy = sy - y0;
      final outY = dy + padY.toInt();
      if (outY < 0 || outY >= targetHeight) continue;

      for (var dx = 0; dx < newW; dx++) {
        final sx = ((dx + 0.5) / scale - 0.5).clamp(0.0, (src.width - 1).toDouble());
        final x0 = sx.floor();
        final x1 = math.min(x0 + 1, src.width - 1);
        final fx = sx - x0;
        final outX = dx + padX.toInt();
        if (outX < 0 || outX >= targetWidth) continue;

        final i00 = (y0 * src.width + x0) * ch;
        final i01 = (y0 * src.width + x1) * ch;
        final i10 = (y1 * src.width + x0) * ch;
        final i11 = (y1 * src.width + x1) * ch;

        double sample(int c) {
          final v00 = src.bytes[i00 + c];
          final v01 = src.bytes[i01 + c];
          final v10 = src.bytes[i10 + c];
          final v11 = src.bytes[i11 + c];
          final top = v00 + (v01 - v00) * fx;
          final bot = v10 + (v11 - v10) * fx;
          return (top + (bot - top) * fy) * inv255;
        }

        final r = isSrcBgr ? sample(2) : sample(0);
        final g = ch >= 2 ? sample(1) : r;
        final b = isSrcBgr ? sample(0) : (ch >= 3 ? sample(2) : r);

        final dstIdx = outY * targetWidth + outX;
        if (bgrOrder) {
          data[dstIdx] = b;
          data[plane + dstIdx] = g;
          data[2 * plane + dstIdx] = r;
        } else {
          data[dstIdx] = r;
          data[plane + dstIdx] = g;
          data[2 * plane + dstIdx] = b;
        }
      }
    }

    return LetterboxTensor(
      nchwData: data,
      inputWidth: targetWidth,
      inputHeight: targetHeight,
      scale: scale,
      padX: padX,
      padY: padY,
      origWidth: src.width,
      origHeight: src.height,
    );
  }

  /// 解码 YOLO11-Ball 输出张量 [1, 5, N]（cx, cy, w, h, conf）为候选框列表。
  static List<BallCandidate> decodeYoloBallOutput({
    required Float32List output,
    required List<int> shape,
    required LetterboxTensor letterbox,
    required int fullFrameWidth,
    required int fullFrameHeight,
    double offsetX = 0.0,
    double offsetY = 0.0,
    double confThreshold = 0.18,
  }) {
    if (shape.length < 3) return const [];
    final channels = shape[1];
    final anchors = shape[2];
    if (channels < 5 || anchors <= 0) return const [];

    final frameArea = math.max(1.0, (fullFrameWidth * fullFrameHeight).toDouble());
    final candidates = <BallCandidate>[];

    for (var i = 0; i < anchors; i++) {
      final conf = output[4 * anchors + i];
      if (conf < confThreshold) continue;

      final cx = output[0 * anchors + i];
      final cy = output[1 * anchors + i];
      final bw = output[2 * anchors + i] / letterbox.scale;
      final bh = output[3 * anchors + i] / letterbox.scale;
      if (bw <= 0 || bh <= 0) continue;

      final center = letterbox.mapToOriginal(cx, cy, offsetX: offsetX, offsetY: offsetY);
      final areaRatio = (bw * bh) / frameArea;
      final aspectRatio = math.max(bw / bh, bh / bw);

      candidates.add(BallCandidate(
        point: Point2D(center.x.floorToDouble(), center.y.floorToDouble()),
        confidence: conf,
        width: bw,
        height: bh,
        areaRatio: areaRatio,
        aspectRatio: aspectRatio,
      ));
    }

    return _nmsBalls(candidates, iouThreshold: 0.45);
  }

  /// 解码 YOLO Pose 输出张量（自动兼容两种格式）：
  /// 1) YOLO26 NMS-Free: [1, N, 57] -> (x1, y1, x2, y2, score, classId, 17*(x, y, s))
  /// 2) Legacy YOLO11:   [1, 56, N] -> (cx, cy, w, h, conf, 17*(x, y, s)) + NMS
  static List<PlayerPose> decodeYoloPoseOutput({
    required Float32List output,
    required List<int> shape,
    required LetterboxTensor letterbox,
    double offsetX = 0.0,
    double offsetY = 0.0,
    double boxConfThreshold = 0.25,
    double keypointConfThreshold = 0.5,
  }) {
    if (shape.length < 3) return const [];

    // Branch 1: YOLO26 NMS-Free [1, N, 57]
    if (shape[2] == 57) {
      final maxDets = shape[1];
      if (maxDets <= 0) return const [];
      final poses = <PlayerPose>[];
      for (var i = 0; i < maxDets; i++) {
        final base = i * 57;
        final boxConf = output[base + 4];
        if (boxConf < boxConfThreshold) continue;
        final classId = output[base + 5].round();
        if (classId != 0) continue; // COCO person class = 0

        final tl = letterbox.mapToOriginal(output[base + 0], output[base + 1],
            offsetX: offsetX, offsetY: offsetY);
        final br = letterbox.mapToOriginal(output[base + 2], output[base + 3],
            offsetX: offsetX, offsetY: offsetY);

        final kps = _decodeKeypoints(
          letterbox: letterbox,
          offsetX: offsetX,
          offsetY: offsetY,
          keypointConfThreshold: keypointConfThreshold,
          coordAt: (k, comp) => output[base + 6 + k * 3 + comp],
        );

        poses.add(PlayerPose(
          keypoints: kps,
          score: boxConf,
          bbox: Rect2D(x1: tl.x, y1: tl.y, x2: br.x, y2: br.y),
        ));
      }
      poses.sort((a, b) => b.score.compareTo(a.score));
      return poses;
    }

    // Branch 2: Legacy YOLO11 [1, 56, N]
    final channels = shape[1];
    final anchors = shape[2];
    if (channels < 56 || anchors <= 0) return const [];

    final rawPoses = <PlayerPose>[];
    for (var i = 0; i < anchors; i++) {
      final boxConf = output[4 * anchors + i];
      if (boxConf < boxConfThreshold) continue;

      final cx = output[0 * anchors + i];
      final cy = output[1 * anchors + i];
      final bw = output[2 * anchors + i];
      final bh = output[3 * anchors + i];

      final tl = letterbox.mapToOriginal(cx - bw / 2, cy - bh / 2,
          offsetX: offsetX, offsetY: offsetY);
      final br = letterbox.mapToOriginal(cx + bw / 2, cy + bh / 2,
          offsetX: offsetX, offsetY: offsetY);

      final kps = _decodeKeypoints(
        letterbox: letterbox,
        offsetX: offsetX,
        offsetY: offsetY,
        keypointConfThreshold: keypointConfThreshold,
        coordAt: (k, comp) => output[(5 + k * 3 + comp) * anchors + i],
      );

      rawPoses.add(PlayerPose(
        keypoints: kps,
        score: boxConf,
        bbox: Rect2D(x1: tl.x, y1: tl.y, x2: br.x, y2: br.y),
      ));
    }

    return _nmsPoses(rawPoses, iouThreshold: 0.45);
  }

  static List<Keypoint> _decodeKeypoints({
    required LetterboxTensor letterbox,
    required double offsetX,
    required double offsetY,
    required double keypointConfThreshold,
    required double Function(int kptIndex, int component) coordAt,
  }) {
    return List<Keypoint>.generate(17, (k) {
      final kx = coordAt(k, 0);
      final ky = coordAt(k, 1);
      final ks = coordAt(k, 2);
      if (ks < keypointConfThreshold) {
        return Keypoint(x: 0, y: 0, score: ks);
      }
      final pt = letterbox.mapToOriginal(kx, ky, offsetX: offsetX, offsetY: offsetY);
      return Keypoint(x: pt.x, y: pt.y, score: ks);
    });
  }

  /// 解码 RTMPose SimCC 输出 [1, 17, 384] / [1, 17, 512]（simcc_split_ratio = 2.0）。
  static List<Keypoint> decodeSimccKeypoints({
    required Float32List simccX,
    required Float32List simccY,
    required int numKeypoints,
    required int binsX,
    required int binsY,
    required Rect2D personCropBox,
    int inputWidth = 192,
    int inputHeight = 256,
    double simccSplitRatio = 2.0,
    double confThreshold = 0.5,
  }) {
    final kps = <Keypoint>[];
    final sx = personCropBox.width / inputWidth;
    final sy = personCropBox.height / inputHeight;

    for (var k = 0; k < numKeypoints; k++) {
      final baseX = k * binsX;
      var bestXIdx = 0;
      var bestXVal = simccX[baseX];
      for (var i = 1; i < binsX; i++) {
        final v = simccX[baseX + i];
        if (v > bestXVal) {
          bestXVal = v;
          bestXIdx = i;
        }
      }

      final baseY = k * binsY;
      var bestYIdx = 0;
      var bestYVal = simccY[baseY];
      for (var i = 1; i < binsY; i++) {
        final v = simccY[baseY + i];
        if (v > bestYVal) {
          bestYVal = v;
          bestYIdx = i;
        }
      }

      final score = math.min(bestXVal, bestYVal);
      if (score < confThreshold) {
        kps.add(Keypoint(x: 0, y: 0, score: score));
      } else {
        final px = personCropBox.x1 + (bestXIdx / simccSplitRatio) * sx;
        final py = personCropBox.y1 + (bestYIdx / simccSplitRatio) * sy;
        kps.add(Keypoint(x: px, y: py, score: score));
      }
    }
    return kps;
  }

  static List<BallCandidate> _nmsBalls(
    List<BallCandidate> boxes, {
    double iouThreshold = 0.45,
  }) {
    if (boxes.length <= 1) return boxes;
    final sorted = List<BallCandidate>.from(boxes)
      ..sort((a, b) => b.confidence.compareTo(a.confidence));
    final keep = <BallCandidate>[];

    for (final cur in sorted) {
      final r1 = Rect2D(
        x1: cur.point.x - cur.width / 2,
        y1: cur.point.y - cur.height / 2,
        x2: cur.point.x + cur.width / 2,
        y2: cur.point.y + cur.height / 2,
      );
      var suppressed = false;
      for (final kept in keep) {
        final r2 = Rect2D(
          x1: kept.point.x - kept.width / 2,
          y1: kept.point.y - kept.height / 2,
          x2: kept.point.x + kept.width / 2,
          y2: kept.point.y + kept.height / 2,
        );
        if (_iou(r1, r2) > iouThreshold) {
          suppressed = true;
          break;
        }
      }
      if (!suppressed) keep.add(cur);
    }
    return keep;
  }

  static List<PlayerPose> _nmsPoses(
    List<PlayerPose> poses, {
    double iouThreshold = 0.45,
  }) {
    if (poses.length <= 1) return poses;
    final sorted = List<PlayerPose>.from(poses)
      ..sort((a, b) => b.score.compareTo(a.score));
    final keep = <PlayerPose>[];

    for (final cur in sorted) {
      var suppressed = false;
      if (cur.bbox != null) {
        for (final kept in keep) {
          if (kept.bbox != null && _iou(cur.bbox!, kept.bbox!) > iouThreshold) {
            suppressed = true;
            break;
          }
        }
      }
      if (!suppressed) keep.add(cur);
    }
    return keep;
  }

  static double _iou(Rect2D a, Rect2D b) {
    final x1 = math.max(a.x1, b.x1);
    final y1 = math.max(a.y1, b.y1);
    final x2 = math.min(a.x2, b.x2);
    final y2 = math.min(a.y2, b.y2);
    final inter = math.max(0.0, x2 - x1) * math.max(0.0, y2 - y1);
    if (inter <= 0) return 0.0;
    final union = a.width * a.height + b.width * b.height - inter;
    return union > 0 ? inter / union : 0.0;
  }
}
