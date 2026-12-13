import 'dart:math' as math;
import 'dart:typed_data';

import '../../core/constants/court_constants.dart';
import '../models/point2d.dart';
import '../models/shot_analytics.dart';
import 'court_mapper.dart';

class _Vec3 {
  const _Vec3(this.x, this.y, this.z);

  final double x;
  final double y;
  final double z;

  double get norm => math.sqrt(x * x + y * y + z * z);

  double dot(_Vec3 o) => x * o.x + y * o.y + z * o.z;

  _Vec3 cross(_Vec3 o) => _Vec3(
        y * o.z - z * o.y,
        z * o.x - x * o.z,
        x * o.y - y * o.x,
      );

  _Vec3 operator +(_Vec3 o) => _Vec3(x + o.x, y + o.y, z + o.z);
  _Vec3 operator -(_Vec3 o) => _Vec3(x - o.x, y - o.y, z - o.z);
  _Vec3 operator *(double s) => _Vec3(x * s, y * s, z * s);

  _Vec3 normalized() {
    final n = norm;
    return n > 1e-12 ? _Vec3(x / n, y / n, z / n) : const _Vec3(0, 0, 1);
  }
}

/// v1.05 从标准球场 4 角点单应矩阵 $\mathbf{H}$ 隐式分解出近似 3D 透视投影矩阵 $\mathbf{P} = \mathbf{K}[\mathbf{R}\mid\mathbf{t}]$。
/// - 零额外标定操作：直接复用现有 4 角点透视框恢复焦距 $f$、旋转外参 $\mathbf{R}$ 与相机位移 $\mathbf{t}$；
/// - 地面（$z=0$）保持亚像素级单应一致，同时自动校验世界 $+Z$（向上）朝画面上方投影。
class MonocularCourtCamera {
  MonocularCourtCamera._({
    required this.focalLengthPx,
    required this.cx,
    required this.cy,
    required this.projMatrix,
  });

  final double focalLengthPx;
  final double cx;
  final double cy;

  /// 行优先 3×4 投影矩阵（长度 12）：世界 (X, Y, Z) [米] -> 图像 (u, v) [像素]
  final Float64List projMatrix;

  factory MonocularCourtCamera.fromCourtMapper(
    CourtMapper mapper, {
    required double imageWidth,
    required double imageHeight,
  }) {
    final w = imageWidth > 16 ? imageWidth : 640.0;
    final h = imageHeight > 16 ? imageHeight : 360.0;
    final cx = w * 0.5;
    final cy = h * 0.5;

    final m = mapper.courtToImageMatrix.m; // 3x3: court -> image
    // 先把主点移至图像中心：(u - cx, v - cy)
    final t00 = m[0] - cx * m[6];
    final t01 = m[1] - cx * m[7];
    final t02 = m[2] - cx * m[8];
    final t10 = m[3] - cy * m[6];
    final t11 = m[4] - cy * m[7];
    final t12 = m[5] - cy * m[8];
    final t20 = m[6];
    final t21 = m[7];
    final t22 = m[8];

    // 利用旋转向量正交 & 等长约束求解有效焦距 f
    double? fOrthSq;
    final orthDen = t20 * t21;
    if (orthDen.abs() > 1e-6) {
      final cand = -(t00 * t01 + t10 * t11) / orthDen;
      if (cand.isFinite && cand > 0) fOrthSq = cand;
    }

    double? fEqSq;
    final eqDen = t21 * t21 - t20 * t20;
    if (eqDen.abs() > 1e-6) {
      final cand = ((t00 * t00 + t10 * t10) - (t01 * t01 + t11 * t11)) / eqDen;
      if (cand.isFinite && cand > 0) fEqSq = cand;
    }

    final defaultF = 0.95 * math.max(w, h);
    double rawF;
    if (fOrthSq != null && fEqSq != null) {
      rawF = orthDen.abs() >= eqDen.abs()
          ? math.sqrt(fOrthSq)
          : math.sqrt(fEqSq);
    } else if (fEqSq != null) {
      rawF = math.sqrt(fEqSq);
    } else if (fOrthSq != null) {
      rawF = math.sqrt(fOrthSq);
    } else {
      rawF = defaultF;
    }

    final f = rawF.clamp(0.50 * w, 2.80 * math.max(w, h));

    var sign = 1.0;
    var a1 = _Vec3(t00 / f, t10 / f, t20);
    var a2 = _Vec3(t01 / f, t11 / f, t21);
    var a3 = _Vec3(t02 / f, t12 / f, t22);

    // 校验球场中心在相机坐标系下的深度 > 0，否则齐次缩放全部取反
    final centerCourt =
        _Vec3(CourtConstants.courtWidth * 0.5, CourtConstants.netY, 1.0);
    final depthCenter =
        a1.z * centerCourt.x + a2.z * centerCourt.y + a3.z * centerCourt.z;
    if (depthCenter < 0) {
      sign = -1.0;
      a1 = a1 * -1.0;
      a2 = a2 * -1.0;
      a3 = a3 * -1.0;
    }

    final normProduct = a1.norm * a2.norm;
    final scale = normProduct > 1e-12 ? (1.0 / math.sqrt(normProduct)) : 1.0;

    final r1 = (a1 * scale).normalized();
    final a2Scaled = a2 * scale;
    final r2 = (a2Scaled - r1 * r1.dot(a2Scaled)).normalized();
    var r3 = r1.cross(r2).normalized();
    final hs = sign * scale;

    Float64List buildP(_Vec3 zAxis) {
      final p = Float64List(12);
      // 第 1, 2, 4 列直接锚定精密单应矩阵 hs * H，保证 z=0 地面与 4 角点零误差重合；
      // 第 3 列使用旋转矩阵单位垂直轴 zAxis 经内参 K 投影，保证高度单位严格为米。
      final p3x = f * zAxis.x + cx * zAxis.z;
      final p3y = f * zAxis.y + cy * zAxis.z;
      final p3z = zAxis.z;
      final rows = [
        [hs * m[0], hs * m[1], p3x, hs * m[2]],
        [hs * m[3], hs * m[4], p3y, hs * m[5]],
        [hs * m[6], hs * m[7], p3z, hs * m[8]],
      ];
      for (var row = 0; row < 3; row++) {
        for (var col = 0; col < 4; col++) {
          p[row * 4 + col] = rows[row][col];
        }
      }
      return p;
    }

    var proj = buildP(r3);
    final camPosTest = MonocularCourtCamera._(
      focalLengthPx: f,
      cx: cx,
      cy: cy,
      projMatrix: proj,
    );
    final groundPt =
        camPosTest.project(CourtConstants.courtWidth * 0.5, CourtConstants.netY, 0.0);
    final highPt =
        camPosTest.project(CourtConstants.courtWidth * 0.5, CourtConstants.netY, 2.0);
    if (groundPt != null && highPt != null && highPt.y > groundPt.y) {
      r3 = r3 * -1.0;
      proj = buildP(r3);
    }

    return MonocularCourtCamera._(
      focalLengthPx: f,
      cx: cx,
      cy: cy,
      projMatrix: proj,
    );
  }

  Point2D? project(double x, double y, double z) {
    final p = projMatrix;
    final w = p[8] * x + p[9] * y + p[10] * z + p[11];
    if (w <= 1e-4) return null;
    final u = (p[0] * x + p[1] * y + p[2] * z + p[3]) / w;
    final v = (p[4] * x + p[5] * y + p[6] * z + p[7]) / w;
    if (!u.isFinite || !v.isFinite) return null;
    return Point2D(u, v);
  }
}

/// v1.05 MonoTrack 方法蒸馏核心求解器：
/// 将受约束 3D 羽毛球二次空气阻力运动方程 + RK4 数值积分 + 2D 像素重投影优化结合，
/// 在无需任何双目设备的情况下，重构每一拍的 3D 轨迹、过网净高、最高弧顶与杀球下压角。
class MonoTrack3DSolver {
  MonoTrack3DSolver._();

  static const double _gravity = 9.81;

  /// 使用 4 阶 Runge-Kutta (RK4) 积分羽毛球 3D 空气阻力方程：
  /// dx/dt = v,  dv/dt = -(||v|| / L_drag) * v + g
  static List<Point3D> integrateRk4({
    required double x0,
    required double y0,
    required double z0,
    required double vx0,
    required double vy0,
    required double vz0,
    required double dragLengthM,
    required List<double> sampleTimesSec,
  }) {
    if (sampleTimesSec.isEmpty) return const [];
    final safeL = dragLengthM.clamp(3.0, 8.0);
    final invL = 1.0 / safeL;

    var x = x0;
    var y = y0;
    var z = z0;
    var vx = vx0;
    var vy = vy0;
    var vz = vz0;
    var tCur = sampleTimesSec.first;

    (double, double, double, double, double, double) deriv(
      double cvx,
      double cvy,
      double cvz,
    ) {
      final speed = math.sqrt(cvx * cvx + cvy * cvy + cvz * cvz);
      final k = speed * invL;
      return (
        cvx,
        cvy,
        cvz,
        -k * cvx,
        -k * cvy,
        -k * cvz - _gravity,
      );
    }

    void stepRk4(double h) {
      final (k1x, k1y, k1z, k1vx, k1vy, k1vz) = deriv(vx, vy, vz);
      final (k2x, k2y, k2z, k2vx, k2vy, k2vz) = deriv(
        vx + 0.5 * h * k1vx,
        vy + 0.5 * h * k1vy,
        vz + 0.5 * h * k1vz,
      );
      final (k3x, k3y, k3z, k3vx, k3vy, k3vz) = deriv(
        vx + 0.5 * h * k2vx,
        vy + 0.5 * h * k2vy,
        vz + 0.5 * h * k2vz,
      );
      final (k4x, k4y, k4z, k4vx, k4vy, k4vz) = deriv(
        vx + h * k3vx,
        vy + h * k3vy,
        vz + h * k3vz,
      );

      x += (h / 6.0) * (k1x + 2.0 * k2x + 2.0 * k3x + k4x);
      y += (h / 6.0) * (k1y + 2.0 * k2y + 2.0 * k3y + k4y);
      z += (h / 6.0) * (k1z + 2.0 * k2z + 2.0 * k3z + k4z);
      vx += (h / 6.0) * (k1vx + 2.0 * k2vx + 2.0 * k3vx + k4vx);
      vy += (h / 6.0) * (k1vy + 2.0 * k2vy + 2.0 * k3vy + k4vy);
      vz += (h / 6.0) * (k1vz + 2.0 * k2vz + 2.0 * k3vz + k4vz);
    }

    final result = <Point3D>[];
    for (final targetT in sampleTimesSec) {
      final dtTotal = targetT - tCur;
      if (dtTotal > 1e-6) {
        final subSteps = math.max(1, (dtTotal / 0.01).ceil());
        final h = dtTotal / subSteps;
        for (var s = 0; s < subSteps; s++) {
          stepRk4(h);
        }
        tCur = targetT;
      }
      result.add(Point3D(x: x, y: y, z: math.max(0.0, z), timeSec: tCur));
    }
    return result;
  }

  /// 对单拍 2D 像素观测序列求解最优 3D 物理飞行剖面。
  static Trajectory3DProfile? solveShot({
    required MonocularCourtCamera camera,
    required List<({double timeSec, Point2D image})> observations,
    required Point2D startCourt,
    required Point2D endCourt,
    required ShotType shotType,
    bool isTerminal = false,
    double courtPixelHeight = 330.0,
  }) {
    if (observations.length < 4) return null;
    final t0 = observations.first.timeSec;
    final duration = observations.last.timeSec - t0;
    final dx = endCourt.x - startCourt.x;
    final dy = endCourt.y - startCourt.y;
    final horizDist = math.sqrt(dx * dx + dy * dy);
    if (duration < 0.10 || horizDist < 1.0) return null;

    final relTimes = observations
        .map((o) => (o.timeSec - t0).clamp(0.0, 6.0))
        .toList(growable: false);

    // 1. 球种物理初值设定 [vx0, vy0, vz0, z0, dragL]
    final isHighArc = shotType == ShotType.clear ||
        shotType == ShotType.lift ||
        shotType == ShotType.serveDeep;
    var initDragL = isHighArc ? 5.2 : 4.6;
    final clampedRatio = (horizDist / initDragL).clamp(0.08, 2.25);
    final vHoriz0 = (initDragL * (math.exp(clampedRatio) - 1.0)) / duration;
    final dirX = dx / math.max(0.2, horizDist);
    final dirY = dy / math.max(0.2, horizDist);

    var initVx0 = vHoriz0 * dirX;
    var initVy0 = vHoriz0 * dirY;
    final double initZ0;
    final double initVz0;
    switch (shotType) {
      case ShotType.smash:
        initZ0 = 2.40;
        initVz0 = -4.2;
      case ShotType.drive:
        initZ0 = 1.50;
        initVz0 = 1.4;
      case ShotType.drop:
        initZ0 = 2.25;
        initVz0 = 1.2;
      case ShotType.netShot:
      case ShotType.serveShort:
        initZ0 = 1.15;
        initVz0 = 4.0;
      case ShotType.clear:
      case ShotType.lift:
      case ShotType.serveDeep:
        initZ0 = shotType == ShotType.clear ? 2.15 : 1.10;
        initVz0 = (0.5 * _gravity * duration + 1.8 / duration).clamp(5.0, 24.0);
    }

    final crossesNet =
        (startCourt.y - CourtConstants.netY) * (endCourt.y - CourtConstants.netY) <
            0;

    final params = <double>[initVx0, initVy0, initVz0, initZ0, initDragL];
    final lowerBounds = <double>[-65.0, -110.0, -35.0, 0.35, 3.6];
    final upperBounds = <double>[65.0, 110.0, 40.0, 3.10, 6.2];
    final baseSteps = <double>[3.5, 6.0, 2.5, 0.25, 0.30];

    double evalCost(List<double> p) {
      final vx = p[0];
      final vy = p[1];
      final vz = p[2];
      final z0 = p[3];
      final dragL = p[4];

      final speed0 = math.sqrt(vx * vx + vy * vy + vz * vz);
      if (speed0 > 118.0) return 1e6 + speed0;

      final pts = integrateRk4(
        x0: startCourt.x,
        y0: startCourt.y,
        z0: z0,
        vx0: vx,
        vy0: vy,
        vz0: vz,
        dragLengthM: dragL,
        sampleTimesSec: relTimes,
      );

      var reprojSum = 0.0;
      var validProj = 0;
      var minZ = double.infinity;
      double? netZ;

      for (var i = 0; i < pts.length; i++) {
        final pt = pts[i];
        if (pt.z < minZ) minZ = pt.z;
        if (i > 0 &&
            (pts[i - 1].y - CourtConstants.netY) * (pt.y - CourtConstants.netY) <=
                0) {
          final dySpan = (pt.y - pts[i - 1].y).abs();
          final alpha = dySpan > 1e-5
              ? ((CourtConstants.netY - pts[i - 1].y).abs() / dySpan)
                  .clamp(0.0, 1.0)
              : 0.5;
          netZ = pts[i - 1].z + (pt.z - pts[i - 1].z) * alpha;
        }
        final proj = camera.project(pt.x, pt.y, pt.z);
        if (proj == null) continue;
        final errPx = proj.distanceTo(observations[i].image);
        // Huber 鲁棒损失（阈值 14px），抗单帧跟踪毛刺
        const delta = 14.0;
        final huber = errPx <= delta
            ? 0.5 * errPx * errPx / delta
            : (errPx - 0.5 * delta);
        reprojSum += huber;
        validProj++;
      }
      if (validProj < 3) return 1e5;

      final normScale = math.max(120.0, courtPixelHeight);
      final reprojLoss = (reprojSum / validProj) / (normScale * 0.04);

      final lastPt = pts.last;
      final endDx = lastPt.x - endCourt.x;
      final endDy = lastPt.y - endCourt.y;
      final endHorizErr = math.sqrt(endDx * endDx + endDy * endDy);

      var physPenalty = 0.0;
      if (minZ < 0.05 && !isTerminal) {
        physPenalty += (0.05 - minZ) * 8.0;
      }
      if (crossesNet && netZ != null && netZ < CourtConstants.netHeight && !isTerminal) {
        physPenalty += (CourtConstants.netHeight - netZ) * 6.0;
      }

      return reprojLoss + endHorizErr * 1.15 + physPenalty;
    }

    // 2. 轻量 4 轮衰减坐标下降优化（每拍 < 2ms）
    var bestCost = evalCost(params);
    for (var round = 0; round < 4; round++) {
      final decay = math.pow(0.48, round).toDouble();
      var improved = false;
      for (var d = 0; d < params.length; d++) {
        final step = baseSteps[d] * decay;
        for (final sign in const [-1.0, 1.0]) {
          final cand = List<double>.from(params);
          cand[d] = (cand[d] + sign * step).clamp(lowerBounds[d], upperBounds[d]);
          final c = evalCost(cand);
          if (c < bestCost - 1e-5) {
            bestCost = c;
            params[d] = cand[d];
            improved = true;
          }
        }
      }
      if (!improved && round >= 1) break;
    }

    // 3. 按均分时间网格（<= 24 点）生成最终平滑 3D 飞行轨迹剖面
    const maxSampleOut = 24;
    final outCount = observations.length <= maxSampleOut
        ? observations.length
        : maxSampleOut;
    final smoothTimes = List<double>.generate(
      outCount,
      (i) => outCount > 1 ? duration * i / (outCount - 1) : 0.0,
      growable: false,
    );
    final smoothPts = integrateRk4(
      x0: startCourt.x,
      y0: startCourt.y,
      z0: params[3],
      vx0: params[0],
      vy0: params[1],
      vz0: params[2],
      dragLengthM: params[4],
      sampleTimesSec: smoothTimes,
    );

    // 重算观测时刻真实平均像素误差 & 过网净高 / 最高弧顶
    final evalPts = integrateRk4(
      x0: startCourt.x,
      y0: startCourt.y,
      z0: params[3],
      vx0: params[0],
      vy0: params[1],
      vz0: params[2],
      dragLengthM: params[4],
      sampleTimesSec: relTimes,
    );
    var errSumPx = 0.0;
    var errCnt = 0;
    for (var i = 0; i < evalPts.length; i++) {
      final pr = camera.project(evalPts[i].x, evalPts[i].y, evalPts[i].z);
      if (pr != null) {
        errSumPx += pr.distanceTo(observations[i].image);
        errCnt++;
      }
    }
    final avgErrPx = errCnt > 0 ? errSumPx / errCnt : 999.0;

    var apexZ = 0.0;
    double? netClearance;
    for (var i = 0; i < smoothPts.length; i++) {
      if (smoothPts[i].z > apexZ) apexZ = smoothPts[i].z;
      if (i > 0 &&
          (smoothPts[i - 1].y - CourtConstants.netY) *
                  (smoothPts[i].y - CourtConstants.netY) <=
              0) {
        final span = (smoothPts[i].y - smoothPts[i - 1].y).abs();
        final alpha = span > 1e-5
            ? ((CourtConstants.netY - smoothPts[i - 1].y).abs() / span)
                .clamp(0.0, 1.0)
            : 0.5;
        final zAtNet =
            smoothPts[i - 1].z + (smoothPts[i].z - smoothPts[i - 1].z) * alpha;
        netClearance = zAtNet - CourtConstants.netHeight;
      }
    }

    final vx0 = params[0];
    final vy0 = params[1];
    final vz0 = params[2];
    final horizV0 = math.sqrt(vx0 * vx0 + vy0 * vy0);
    final totalV0 = math.sqrt(vx0 * vx0 + vy0 * vy0 + vz0 * vz0);
    final elevationDeg = math.atan2(vz0, math.max(0.1, horizV0)) * 180.0 / math.pi;

    return Trajectory3DProfile(
      points3D: List<Point3D>.unmodifiable(smoothPts),
      launchSpeed3DKmh: (totalV0 * 3.6).clamp(20.0, 420.0),
      launchElevationDeg: elevationDeg.clamp(-75.0, 82.0),
      apexHeightM: apexZ.clamp(0.2, 12.0),
      netClearanceM: netClearance?.clamp(-1.5, 8.0),
      reprojectionErrorPx: avgErrPx,
      estimatedDragLengthM: params[4],
    );
  }
}
