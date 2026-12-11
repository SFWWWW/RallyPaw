import 'dart:math' as math;
import 'dart:typed_data';

import '../../core/constants/court_constants.dart';
import '../models/detection_record.dart';
import '../models/frame_data.dart';
import '../models/point2d.dart';

/// 单帧回合状态机转换事件。
class RallyStepResult {
  const RallyStepResult({
    required this.isCourtView,
    required this.matchScore,
    required this.rallyActive,
    required this.rallyCount,
    required this.rallyStarted,
    required this.rallyEnded,
  });

  final bool isCourtView;
  final double matchScore;
  final bool rallyActive;
  final int rallyCount;
  final bool rallyStarted;
  final bool rallyEnded;
}

/// 回合检测器：
/// 1. 在线阶段：基于归一化互相关 (NCC) 的球场模板匹配（阈值 0.75）+ 连续 5 帧开局/结束状态机
/// 2. 离线聚合阶段：基于 detections.jsonl 帧间隔 (>100 帧) 分割并过滤 <150 帧短回合，统计各回合运动指标
class RallyDetector {
  RallyDetector({
    this.matchThreshold = CourtConstants.courtTemplateMatchThreshold,
    this.courtViewFramesThreshold = CourtConstants.courtViewFramesThreshold,
    this.nonCourtFramesThreshold = CourtConstants.nonCourtFramesThreshold,
  });

  final double matchThreshold;
  final int courtViewFramesThreshold;
  final int nonCourtFramesThreshold;

  static const int _sampleW = 96;
  static const int _sampleH = 54;

  Float32List? _templateNormGray;
  double _templateNormDenom = 0.0;

  int _consecutiveCourtFrames = 0;
  int _consecutiveNonCourtFrames = 0;
  bool _rallyActive = false;
  int _rallyCount = 0;

  bool get rallyActive => _rallyActive;
  int get rallyCount => _rallyCount;

  /// 设置球场模板图（降采样为 96×54 零均值灰度向量，单帧 NCC 耗时 <0.1ms）。
  void setTemplate(FrameImage templateImage) {
    final (vec, denom) = _extractNormalizedGray(templateImage);
    _templateNormGray = vec;
    _templateNormDenom = denom;
  }

  /// 评估当前帧是否为标准球场比赛视图（TM_CCOEFF_NORMED >= 0.75）。
  double computeMatchScore(FrameImage frame) {
    final tmpl = _templateNormGray;
    if (tmpl == null || _templateNormDenom <= 1e-6) return 1.0;

    final (vec, denom) = _extractNormalizedGray(frame);
    if (denom <= 1e-6) return 0.0;

    var dot = 0.0;
    for (var i = 0; i < vec.length; i++) {
      dot += vec[i] * tmpl[i];
    }
    return (dot / (denom * _templateNormDenom)).clamp(-1.0, 1.0);
  }

  /// 推进一步回合状态机（支持真实帧或直接传入 matchScore 便于测试）。
  RallyStepResult step({FrameImage? frame, double? overrideMatchScore}) {
    final score = overrideMatchScore ??
        (frame != null ? computeMatchScore(frame) : 1.0);
    final isCourt = score >= matchThreshold;

    if (isCourt) {
      _consecutiveCourtFrames++;
      _consecutiveNonCourtFrames = 0;
    } else {
      _consecutiveNonCourtFrames++;
      _consecutiveCourtFrames = 0;
    }

    var started = false;
    var ended = false;

    if (_consecutiveCourtFrames >= courtViewFramesThreshold && !_rallyActive) {
      _rallyActive = true;
      _rallyCount++;
      started = true;
    }

    if (_consecutiveNonCourtFrames >= nonCourtFramesThreshold && _rallyActive) {
      _rallyActive = false;
      ended = true;
    }

    return RallyStepResult(
      isCourtView: isCourt,
      matchScore: score,
      rallyActive: _rallyActive,
      rallyCount: _rallyCount,
      rallyStarted: started,
      rallyEnded: ended,
    );
  }

  void reset() {
    _consecutiveCourtFrames = 0;
    _consecutiveNonCourtFrames = 0;
    _rallyActive = false;
    _rallyCount = 0;
  }

  (Float32List, double) _extractNormalizedGray(FrameImage imgData) {
    final count = _sampleW * _sampleH;
    final vec = Float32List(count);
    final ch = imgData.channels;
    final w = imgData.width;
    final h = imgData.height;
    final bytes = imgData.bytes;

    var sum = 0.0;
    var idx = 0;
    for (var sy = 0; sy < _sampleH; sy++) {
      final y = ((sy + 0.5) * h / _sampleH).floor().clamp(0, h - 1);
      for (var sx = 0; sx < _sampleW; sx++) {
        final x = ((sx + 0.5) * w / _sampleW).floor().clamp(0, w - 1);
        final pIdx = (y * w + x) * ch;
        double g;
        if (ch == 1) {
          g = bytes[pIdx].toDouble();
        } else if (imgData.format == FramePixelFormat.bgr888) {
          g = 0.114 * bytes[pIdx] +
              0.587 * bytes[pIdx + 1] +
              0.299 * bytes[pIdx + 2];
        } else {
          g = 0.299 * bytes[pIdx] +
              0.587 * bytes[pIdx + 1] +
              0.114 * bytes[pIdx + 2];
        }
        vec[idx++] = g;
        sum += g;
      }
    }

    final mean = sum / count;
    var sqSum = 0.0;
    for (var i = 0; i < count; i++) {
      final d = vec[i] - mean;
      vec[i] = d;
      sqSum += d * d;
    }
    return (vec, math.sqrt(sqSum));
  }

  /// 对整场 detections.jsonl 记录进行回合分段与短回合过滤
  /// （1:1 移植 player_positions_zh.py：帧间隔 > 100 切分，长度 < 150 帧过滤）。
  static List<RallySegmentStats> segmentAndSummarizeRallies(
    List<DetectionRecord> records, {
    required double fps,
    int frameGapThreshold = 100,
    int minRallyFrames = CourtConstants.minValidRallyFrames,
  }) {
    if (records.isEmpty) return const [];

    final breaks = <int>[];
    for (var i = 0; i < records.length - 1; i++) {
      if (records[i + 1].frame - records[i].frame > frameGapThreshold) {
        breaks.add(i + 1);
      }
    }

    final ranges = <(int start, int end)>[];
    var start = 0;
    for (final b in breaks) {
      ranges.add((start, b));
      start = b;
    }
    if (start < records.length) {
      ranges.add((start, records.length));
    }

    final validRanges =
        ranges.where((r) => (r.$2 - r.$1) >= minRallyFrames).toList();

    final summaries = <RallySegmentStats>[];
    for (var i = 0; i < validRanges.length; i++) {
      final (sIdx, eIdx) = validRanges[i];
      final slice = records.sublist(sIdx, eIdx);
      final upper = _calcPlayerSeriesStats(
        slice
            .where((r) =>
                r.upperPlayer.court != null &&
                r.upperPlayer.court!.x >= 0 &&
                r.upperPlayer.court!.y >= 0)
            .map((r) => (r.frame, r.upperPlayer.court!))
            .toList(),
        fps,
      );
      final lower = _calcPlayerSeriesStats(
        slice
            .where((r) =>
                r.lowerPlayer.court != null &&
                r.lowerPlayer.court!.x >= 0 &&
                r.lowerPlayer.court!.y >= 0)
            .map((r) => (r.frame, r.lowerPlayer.court!))
            .toList(),
        fps,
      );

      summaries.add(RallySegmentStats(
        rallyId: i + 1,
        startFrame: slice.first.frame,
        endFrame: slice.last.frame,
        upperDistance: upper.$1,
        upperAvgSpeed: upper.$2,
        upperMaxSpeed: upper.$3,
        lowerDistance: lower.$1,
        lowerAvgSpeed: lower.$2,
        lowerMaxSpeed: lower.$3,
      ));
    }
    return summaries;
  }

  static (double dist, double avgSpeed, double maxSpeed) _calcPlayerSeriesStats(
    List<(int frame, Point2D pos)> series,
    double fps,
  ) {
    if (series.length < 2 || fps <= 0) return (0.0, 0.0, 0.0);

    final maxFrameDist = CourtConstants.maxHumanSpeed / fps;
    const step = CourtConstants.speedSampleInterval;
    final last = series.length - 1;
    final sampleIndices = <int>[];
    if (last < step) {
      sampleIndices.addAll([0, last]);
    } else {
      for (var i = 0; i <= last; i += step) {
        sampleIndices.add(i);
      }
      if (sampleIndices.last != last) sampleIndices.add(last);
    }

    var totalDist = 0.0;
    var maxSpeed = 0.0;

    for (var i = 0; i < sampleIndices.length - 1; i++) {
      final idx1 = sampleIndices[i];
      final idx2 = sampleIndices[i + 1];
      final dist = series[idx1].$2.distanceTo(series[idx2].$2);
      final frameDiff = math.max(1, series[idx2].$1 - series[idx1].$1);
      final timeDiff = frameDiff / fps;
      final maxPossible = maxFrameDist * (idx2 - idx1);

      if (dist > CourtConstants.minMovementThreshold && dist < maxPossible) {
        totalDist += dist;
        if (timeDiff > 0) {
          final spd = math.min(dist / timeDiff, CourtConstants.maxHumanSpeed);
          if (spd > maxSpeed) maxSpeed = spd;
        }
      }
    }

    final totalTime = (series.last.$1 - series.first.$1) / fps;
    final avgSpeed = totalTime > 0 ? totalDist / totalTime : 0.0;
    double r2(double v) => (v * 100.0).round() / 100.0;
    return (r2(totalDist), r2(avgSpeed), r2(maxSpeed));
  }
}
