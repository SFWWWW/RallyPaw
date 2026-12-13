import 'dart:math' as math;

import '../../core/constants/court_constants.dart';
import '../models/point2d.dart';
import '../models/shot_analytics.dart';
import 'court_mapper.dart';

class _OnlineSample {
  const _OnlineSample({
    required this.frame,
    required this.timeSec,
    required this.ballImage,
    required this.upperFoot,
    required this.lowerFoot,
  });

  final int frame;
  final double timeSec;
  final Point2D ballImage;
  final Point2D? upperFoot;
  final Point2D? lowerFoot;
}

/// 在线逐帧击球初速快照（用于驱动标注视频独立的实时「击球球速框」）。
class OnlineShotSpeedSnapshot {
  const OnlineShotSpeedSnapshot({
    this.launchSpeedKmh,
    this.hitter,
    this.hitFrame = 0,
    this.hitCount = 0,
  });

  static const empty = OnlineShotSpeedSnapshot();

  /// 最近一次有效击球后的离拍初速（km/h；尚未发球/回合刚重置时为 `null`）。
  final double? launchSpeedKmh;
  final PlayerSide? hitter;
  final int hitFrame;
  final int hitCount;
}

/// v1.04 在线滑窗击球测速器：
/// - 在流水线逐帧推理/编码阶段即时监测击球拐点（仅需滞后 ~2 帧 / ~67ms 出球初段即可测出初速）；
/// - 每次检测到新击球（含回合首拍发球）立即刷新 `current.launchSpeedKmh` 并保持显示直到下一拍击球；
/// - 回合结束或新回合开始时调用 [resetRally] 清空滑窗与球速框读数。
class OnlineShotSpeedEstimator {
  OnlineShotSpeedEstimator({
    required this.courtMapper,
    this.minHitIntervalSec = 0.28,
  });

  final CourtMapper courtMapper;
  final double minHitIntervalSec;

  final List<_OnlineSample> _window = <_OnlineSample>[];
  OnlineShotSpeedSnapshot _current = OnlineShotSpeedSnapshot.empty;
  double? _lastHitTimeSec;
  PlayerSide? _lastHitter;
  bool _capturedServeInCurrentSegment = false;

  OnlineShotSpeedSnapshot get current => _current;

  void resetRally() {
    _window.clear();
    _current = OnlineShotSpeedSnapshot.empty;
    _lastHitTimeSec = null;
    _lastHitter = null;
    _capturedServeInCurrentSegment = false;
  }

  OnlineShotSpeedSnapshot update({
    required int frameIndex,
    required double timeSec,
    required Point2D? ballImage,
    Point2D? upperFoot,
    Point2D? lowerFoot,
  }) {
    if (ballImage == null) {
      return _current;
    }

    // 丢球过长（>0.65s）视作新片段起始（保留当前显示值直到下次有效击球）
    if (_window.isNotEmpty && timeSec - _window.last.timeSec > 0.65) {
      _window.clear();
      _capturedServeInCurrentSegment = false;
    }

    _window.add(_OnlineSample(
      frame: frameIndex,
      timeSec: timeSec,
      ballImage: ballImage,
      upperFoot: upperFoot,
      lowerFoot: lowerFoot,
    ));
    if (_window.length > 16) {
      _window.removeAt(0);
    }

    // 1. 回合初始首拍发球捕获（前 3 帧稳定飞出）
    if (_current.hitCount == 0 &&
        !_capturedServeInCurrentSegment &&
        _window.length >= 3) {
      final s0 = _window[0];
      final s2 = _window[2];
      final dtServe = s2.timeSec - s0.timeSec;
      final dispPx = s0.ballImage.distanceTo(s2.ballImage);
      final courtH = _estimateCourtPixelHeight();
      if (dtServe >= 0.04 && dtServe <= 0.25 && dispPx >= courtH * 0.03) {
        final dy = s2.ballImage.y - s0.ballImage.y;
        final hitter = dy >= 0 ? PlayerSide.upper : PlayerSide.lower;
        final speedKmh = _computeLocalLaunchSpeedKmh(
          start: s0,
          end: s2,
          hitter: hitter,
        );
        if (speedKmh != null) {
          _capturedServeInCurrentSegment = true;
          _lastHitTimeSec = s0.timeSec;
          _lastHitter = hitter;
          _current = OnlineShotSpeedSnapshot(
            launchSpeedKmh: speedKmh,
            hitter: hitter,
            hitFrame: s0.frame,
            hitCount: _current.hitCount + 1,
          );
        }
      }
    }

    // 2. 滑窗击球拐点检测（在 idx = len - 3 处检验，使用 idx -> idx+2 两帧出球初段测速）
    if (_window.length >= 5) {
      final idx = _window.length - 3;
      final prev = _window[idx - 2];
      final cur = _window[idx];
      final next = _window[idx + 2];

      final dtIn = cur.timeSec - prev.timeSec;
      final dtOut = next.timeSec - cur.timeSec;
      if (dtIn > 1e-4 && dtOut > 1e-4) {
        final vxIn = (cur.ballImage.x - prev.ballImage.x) / dtIn;
        final vyIn = (cur.ballImage.y - prev.ballImage.y) / dtIn;
        final vxOut = (next.ballImage.x - cur.ballImage.x) / dtOut;
        final vyOut = (next.ballImage.y - cur.ballImage.y) / dtOut;

        final speedIn = math.sqrt(vxIn * vxIn + vyIn * vyIn);
        final speedOut = math.sqrt(vxOut * vxOut + vyOut * vyOut);
        final courtH = _estimateCourtPixelHeight();
        final minSpeed = math.max(45.0, courtH * 0.14);

        if (speedOut >= minSpeed || speedIn >= minSpeed) {
          var angleDeg = 0.0;
          if (speedIn > 1e-3 && speedOut > 1e-3) {
            final cosTheta =
                ((vxIn * vxOut + vyIn * vyOut) / (speedIn * speedOut))
                    .clamp(-1.0, 1.0);
            angleDeg = math.acos(cosTheta) * 180.0 / math.pi;
          }
          final vyReversed =
              (vyIn > 25 && vyOut < -25) || (vyIn < -25 && vyOut > 25);
          final dv = math.sqrt(
            (vxOut - vxIn) * (vxOut - vxIn) + (vyOut - vyIn) * (vyOut - vyIn),
          );
          final speedSurge =
              speedOut > speedIn * 1.35 && speedOut > minSpeed * 1.4;

          final (hitter, normDist) = _inferHitter(
            sample: cur,
            vyOut: vyOut,
            courtH: courtH,
          );
          final proxScore = normDist != null
              ? (1.0 - (normDist / 1.85)).clamp(0.0, 1.0)
              : 0.35;

          final xContinuous = vxIn * vxOut >= -400.0;
          final isNaturalApex = vyIn < -15 &&
              vyOut > 15 &&
              !speedSurge &&
              xContinuous &&
              (normDist == null || normDist > 0.72) &&
              dv < courtH * 1.35;

          final kinematicPass = angleDeg >= 40.0 ||
              (vyReversed && speedOut >= minSpeed) ||
              (speedSurge && proxScore >= 0.45);

          final angleScore = ((angleDeg - 30.0) / 95.0).clamp(0.0, 1.0);
          final accelScore = (dv / (courtH * 1.4)).clamp(0.0, 1.0);
          final score = (angleScore * 0.45) +
              (accelScore * 0.25) +
              (proxScore * 0.30) +
              (vyReversed ? 0.12 : 0.0);

          final cooldownOk = _lastHitTimeSec == null ||
              (cur.timeSec - _lastHitTimeSec!).abs() >= minHitIntervalSec;
          final alternationOk = _lastHitter == null ||
              hitter != _lastHitter ||
              (cur.timeSec - (_lastHitTimeSec ?? 0.0)) > 0.65;

          if (!isNaturalApex &&
              kinematicPass &&
              score >= 0.46 &&
              cooldownOk &&
              alternationOk) {
            final speedKmh = _computeLocalLaunchSpeedKmh(
              start: cur,
              end: next,
              hitter: hitter,
            );
            if (speedKmh != null) {
              _lastHitTimeSec = cur.timeSec;
              _lastHitter = hitter;
              _current = OnlineShotSpeedSnapshot(
                launchSpeedKmh: speedKmh,
                hitter: hitter,
                hitFrame: cur.frame,
                hitCount: _current.hitCount + 1,
              );
            }
          }
        }
      }
    }

    return _current;
  }

  /// 基于出球方所在深度行局部米/像素比 + 单应纵深投影补偿 + 半窗二次阻力回推计算在线出球初速（km/h）。
  /// 注意：当位移过小或换算初速低于 45 km/h 时视为纵深穿帧或轻微抖动，返回 `null` 避免污染并覆盖上一拍有效球速。
  double? _computeLocalLaunchSpeedKmh({
    required _OnlineSample start,
    required _OnlineSample end,
    required PlayerSide hitter,
  }) {
    final dtWin = end.timeSec - start.timeSec;
    if (dtWin <= 1e-4 || dtWin > 0.30) return null;

    // 计算击球深度行的局部米/像素比例
    final double depthY;
    final foot = hitter == PlayerSide.upper ? start.upperFoot : start.lowerFoot;
    if (foot != null) {
      depthY = courtMapper
          .imageToCourt(foot, roundTo2Decimals: false)
          .y
          .clamp(0.5, CourtConstants.courtLength - 0.5);
    } else {
      depthY = hitter == PlayerSide.upper ? 2.2 : 11.2;
    }

    final leftImg = courtMapper.courtToImage(Point2D(0.0, depthY));
    final rightImg =
        courtMapper.courtToImage(Point2D(CourtConstants.courtWidth, depthY));
    final rowWidthPx = leftImg.distanceTo(rightImg);
    if (rowWidthPx < 40.0) return null;

    final meterPerPx = CourtConstants.courtWidth / rowWidthPx;
    final dispPx = start.ballImage.distanceTo(end.ballImage);
    final distImgM = dispPx * meterPerPx;

    // 融合球场单应投影位移（限制上限 5.0m 防止高空挑球产生透视虚高）
    final startCourt =
        courtMapper.imageToCourt(start.ballImage, roundTo2Decimals: false);
    final endCourt =
        courtMapper.imageToCourt(end.ballImage, roundTo2Decimals: false);
    final distCourtM = startCourt.distanceTo(endCourt).clamp(0.0, 5.0);
    final distM = math.max(distImgM, distCourtM * 0.65);

    final courtH = _estimateCourtPixelHeight();
    if (dispPx < courtH * 0.032 && distM < 0.45) return null;

    final vWinMps = distM / dtWin;
    if (vWinMps < 4.0) return null;

    const dragL = 4.6;
    final v0Mps = vWinMps * math.exp((distM * 1.15) / (2.0 * dragL));
    final v0Kmh = v0Mps * 3.6;
    // 移除 30 km/h 盲目兜底钳位：低于 45 km/h 说明画面有效位移不足（纵深/抖动），放弃覆盖上一拍读数
    if (v0Kmh < 45.0) return null;
    return double.parse(v0Kmh.clamp(45.0, 380.0).toStringAsFixed(1));
  }

  (PlayerSide, double?) _inferHitter({
    required _OnlineSample sample,
    required double vyOut,
    required double courtH,
  }) {
    final topW = courtMapper
        .courtToImage(const Point2D(0, 1.5))
        .distanceTo(
          courtMapper.courtToImage(const Point2D(CourtConstants.courtWidth, 1.5)),
        );
    final botW = courtMapper
        .courtToImage(const Point2D(0, 11.5))
        .distanceTo(
          courtMapper.courtToImage(const Point2D(CourtConstants.courtWidth, 11.5)),
        );
    final upperScalePx =
        math.max(38.0, (topW / CourtConstants.courtWidth) * 1.8);
    final lowerScalePx =
        math.max(55.0, (botW / CourtConstants.courtWidth) * 1.8);

    double? normDist(Point2D? foot, double bodyH) {
      if (foot == null) return null;
      final anchors = [
        foot,
        Point2D(foot.x, foot.y - bodyH * 0.55),
        Point2D(foot.x, foot.y - bodyH * 0.95),
        Point2D(foot.x, foot.y - bodyH * 1.30),
      ];
      var best = double.infinity;
      for (final a in anchors) {
        final d = a.distanceTo(sample.ballImage);
        if (d < best) best = d;
      }
      return best / bodyH;
    }

    final dU = normDist(sample.upperFoot, upperScalePx);
    final dL = normDist(sample.lowerFoot, lowerScalePx);
    var uCost = dU ?? 2.5;
    var lCost = dL ?? 2.5;
    if (vyOut > 55) {
      uCost -= 0.35;
      lCost += 0.35;
    } else if (vyOut < -55) {
      lCost -= 0.35;
      uCost += 0.35;
    }

    if (dU != null || dL != null) {
      return uCost <= lCost ? (PlayerSide.upper, dU) : (PlayerSide.lower, dL);
    }
    if (vyOut.abs() > 35) {
      return vyOut > 0
          ? (PlayerSide.upper, null)
          : (PlayerSide.lower, null);
    }
    return sample.ballImage.y < courtMapper.midHeight
        ? (PlayerSide.upper, null)
        : (PlayerSide.lower, null);
  }

  double _estimateCourtPixelHeight() {
    final topL = courtMapper.courtToImage(const Point2D(0, 0));
    final topR =
        courtMapper.courtToImage(const Point2D(CourtConstants.courtWidth, 0));
    final botL =
        courtMapper.courtToImage(const Point2D(0, CourtConstants.courtLength));
    final botR = courtMapper.courtToImage(
      const Point2D(CourtConstants.courtWidth, CourtConstants.courtLength),
    );
    return math.max(
      180.0,
      (((botL.y + botR.y) - (topL.y + topR.y)) * 0.5).abs(),
    );
  }
}
