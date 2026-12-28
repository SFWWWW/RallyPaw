use serde::{Deserialize, Serialize};

use crate::court::{CourtConstants, CourtMapper, Point2D};

#[derive(Debug, Clone, Copy)]
struct Vec3 {
    x: f64,
    y: f64,
    z: f64,
}

impl Vec3 {
    const fn new(x: f64, y: f64, z: f64) -> Self {
        Self { x, y, z }
    }

    fn norm(self) -> f64 {
        (self.x * self.x + self.y * self.y + self.z * self.z).sqrt()
    }

    fn dot(self, o: Self) -> f64 {
        self.x * o.x + self.y * o.y + self.z * o.z
    }

    fn cross(self, o: Self) -> Self {
        Self::new(
            self.y * o.z - self.z * o.y,
            self.z * o.x - self.x * o.z,
            self.x * o.y - self.y * o.x,
        )
    }

    fn scale(self, s: f64) -> Self {
        Self::new(self.x * s, self.y * s, self.z * s)
    }

    fn sub(self, o: Self) -> Self {
        Self::new(self.x - o.x, self.y - o.y, self.z - o.z)
    }

    fn normalized(self) -> Self {
        let n = self.norm();
        if n > 1e-12 {
            self.scale(1.0 / n)
        } else {
            Self::new(0.0, 0.0, 1.0)
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ShotType {
    ServeShort,
    ServeDeep,
    Clear,
    Drop,
    Smash,
    Drive,
    Lift,
    NetShot,
    Unknown,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Point3D {
    pub x: f64,
    pub y: f64,
    pub z: f64,
    pub time_sec: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Observation2D {
    pub time_sec: f64,
    pub image: Point2D,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Trajectory3DProfile {
    pub points_3d: Vec<Point3D>,
    pub launch_speed_3d_kmh: f64,
    pub launch_elevation_deg: f64,
    pub apex_height_m: f64,
    pub net_clearance_m: Option<f64>,
    pub reprojection_error_px: f64,
    pub estimated_drag_length_m: f64,
}

/// Implicit 3D perspective camera decomposed from the 4-corner court homography.
/// Columns 1, 2, 4 of P are anchored directly to `hs * H`, guaranteeing 0.00 px drift on z = 0.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct MonocularCourtCamera {
    pub focal_length_px: f64,
    pub cx: f64,
    pub cy: f64,
    pub proj_matrix: [f64; 12],
}

impl MonocularCourtCamera {
    pub fn from_court_mapper(mapper: &CourtMapper, image_width: f64, image_height: f64) -> Self {
        let w = if image_width > 16.0 { image_width } else { 640.0 };
        let h = if image_height > 16.0 { image_height } else { 360.0 };
        let cx = w * 0.5;
        let cy = h * 0.5;

        let m = mapper.court_to_image_matrix.m;
        let t00 = m[0] - cx * m[6];
        let t01 = m[1] - cx * m[7];
        let t02 = m[2] - cx * m[8];
        let t10 = m[3] - cy * m[6];
        let t11 = m[4] - cy * m[7];
        let t12 = m[5] - cy * m[8];
        let t20 = m[6];
        let t21 = m[7];
        let t22 = m[8];

        let orth_den = t20 * t21;
        let f_orth_sq = if orth_den.abs() > 1e-6 {
            let cand = -(t00 * t01 + t10 * t11) / orth_den;
            (cand.is_finite() && cand > 0.0).then_some(cand)
        } else {
            None
        };

        let eq_den = t21 * t21 - t20 * t20;
        let f_eq_sq = if eq_den.abs() > 1e-6 {
            let cand = ((t00 * t00 + t10 * t10) - (t01 * t01 + t11 * t11)) / eq_den;
            (cand.is_finite() && cand > 0.0).then_some(cand)
        } else {
            None
        };

        let default_f = 0.95 * w.max(h);
        let raw_f = match (f_orth_sq, f_eq_sq) {
            (Some(fo), Some(fe)) => {
                if orth_den.abs() >= eq_den.abs() {
                    fo.sqrt()
                } else {
                    fe.sqrt()
                }
            }
            (None, Some(fe)) => fe.sqrt(),
            (Some(fo), None) => fo.sqrt(),
            (None, None) => default_f,
        };

        let f = raw_f.clamp(0.50 * w, 2.80 * w.max(h));

        let mut sign = 1.0_f64;
        let mut a1 = Vec3::new(t00 / f, t10 / f, t20);
        let mut a2 = Vec3::new(t01 / f, t11 / f, t21);
        let a3 = Vec3::new(t02 / f, t12 / f, t22);

        let depth_center = a1.z * (CourtConstants::COURT_WIDTH * 0.5)
            + a2.z * CourtConstants::NET_Y
            + a3.z;
        if depth_center < 0.0 {
            sign = -1.0;
            a1 = a1.scale(-1.0);
            a2 = a2.scale(-1.0);
        }

        let norm_product = a1.norm() * a2.norm();
        let scale = if norm_product > 1e-12 {
            1.0 / norm_product.sqrt()
        } else {
            1.0
        };

        let r1 = a1.scale(scale).normalized();
        let a2_scaled = a2.scale(scale);
        let r2 = a2_scaled.sub(r1.scale(r1.dot(a2_scaled))).normalized();
        let mut r3 = r1.cross(r2).normalized();
        let hs = sign * scale;

        let build_p = |z_axis: Vec3| -> [f64; 12] {
            let p3x = f * z_axis.x + cx * z_axis.z;
            let p3y = f * z_axis.y + cy * z_axis.z;
            let p3z = z_axis.z;
            [
                hs * m[0], hs * m[1], p3x, hs * m[2],
                hs * m[3], hs * m[4], p3y, hs * m[5],
                hs * m[6], hs * m[7], p3z, hs * m[8],
            ]
        };

        let mut proj = build_p(r3);
        let test_cam = Self {
            focal_length_px: f,
            cx,
            cy,
            proj_matrix: proj,
        };
        if let (Some(ground_pt), Some(high_pt)) = (
            test_cam.project(CourtConstants::COURT_WIDTH * 0.5, CourtConstants::NET_Y, 0.0),
            test_cam.project(CourtConstants::COURT_WIDTH * 0.5, CourtConstants::NET_Y, 2.0),
        ) {
            if high_pt.y > ground_pt.y {
                r3 = r3.scale(-1.0);
                proj = build_p(r3);
            }
        }

        Self {
            focal_length_px: f,
            cx,
            cy,
            proj_matrix: proj,
        }
    }

    pub fn project(&self, x: f64, y: f64, z: f64) -> Option<Point2D> {
        let p = self.proj_matrix;
        let w = p[8] * x + p[9] * y + p[10] * z + p[11];
        if w <= 1e-4 {
            return None;
        }
        let u = (p[0] * x + p[1] * y + p[2] * z + p[3]) / w;
        let v = (p[4] * x + p[5] * y + p[6] * z + p[7]) / w;
        if !u.is_finite() || !v.is_finite() {
            return None;
        }
        Some(Point2D::new(u, v))
    }
}

pub struct MonoTrack3DSolver;

impl MonoTrack3DSolver {
    const GRAVITY: f64 = 9.81;

    /// 4th-order Runge-Kutta integration for quadratic shuttlecock aerodynamic drag:
    /// dx/dt = v, dv/dt = -(||v|| / L_drag) * v + g
    #[allow(clippy::too_many_arguments)]
    pub fn integrate_rk4(
        x0: f64,
        y0: f64,
        z0: f64,
        vx0: f64,
        vy0: f64,
        vz0: f64,
        drag_length_m: f64,
        sample_times_sec: &[f64],
    ) -> Vec<Point3D> {
        if sample_times_sec.is_empty() {
            return Vec::new();
        }
        let safe_l = drag_length_m.clamp(3.0, 8.0);
        let inv_l = 1.0 / safe_l;

        let mut x = x0;
        let mut y = y0;
        let mut z = z0;
        let mut vx = vx0;
        let mut vy = vy0;
        let mut vz = vz0;
        let mut t_cur = sample_times_sec[0];

        let deriv = |cvx: f64, cvy: f64, cvz: f64| -> (f64, f64, f64, f64, f64, f64) {
            let speed = (cvx * cvx + cvy * cvy + cvz * cvz).sqrt();
            let k = speed * inv_l;
            (cvx, cvy, cvz, -k * cvx, -k * cvy, -k * cvz - Self::GRAVITY)
        };

        let mut result = Vec::with_capacity(sample_times_sec.len());
        for &target_t in sample_times_sec {
            let dt_total = target_t - t_cur;
            if dt_total > 1e-6 {
                let sub_steps = ((dt_total / 0.01).ceil() as usize).max(1);
                let h = dt_total / (sub_steps as f64);
                for _ in 0..sub_steps {
                    let (k1x, k1y, k1z, k1vx, k1vy, k1vz) = deriv(vx, vy, vz);
                    let (k2x, k2y, k2z, k2vx, k2vy, k2vz) = deriv(
                        vx + 0.5 * h * k1vx,
                        vy + 0.5 * h * k1vy,
                        vz + 0.5 * h * k1vz,
                    );
                    let (k3x, k3y, k3z, k3vx, k3vy, k3vz) = deriv(
                        vx + 0.5 * h * k2vx,
                        vy + 0.5 * h * k2vy,
                        vz + 0.5 * h * k2vz,
                    );
                    let (k4x, k4y, k4z, k4vx, k4vy, k4vz) =
                        deriv(vx + h * k3vx, vy + h * k3vy, vz + h * k3vz);

                    x += (h / 6.0) * (k1x + 2.0 * k2x + 2.0 * k3x + k4x);
                    y += (h / 6.0) * (k1y + 2.0 * k2y + 2.0 * k3y + k4y);
                    z += (h / 6.0) * (k1z + 2.0 * k2z + 2.0 * k3z + k4z);
                    vx += (h / 6.0) * (k1vx + 2.0 * k2vx + 2.0 * k3vx + k4vx);
                    vy += (h / 6.0) * (k1vy + 2.0 * k2vy + 2.0 * k3vy + k4vy);
                    vz += (h / 6.0) * (k1vz + 2.0 * k2vz + 2.0 * k3vz + k4vz);
                }
                t_cur = target_t;
            }
            result.push(Point3D {
                x,
                y,
                z: z.max(0.0),
                time_sec: t_cur,
            });
        }
        result
    }

    /// Reconstruct 3D shuttlecock trajectory from monocular 2D observations (1:1 parity with v1.0.5/v1.0.6 Dart).
    pub fn solve_shot(
        camera: &MonocularCourtCamera,
        observations: &[Observation2D],
        start_court: Point2D,
        end_court: Point2D,
        shot_type: ShotType,
        is_terminal: bool,
        court_pixel_height: f64,
    ) -> Option<Trajectory3DProfile> {
        if observations.len() < 4 {
            return None;
        }
        let t0 = observations.first()?.time_sec;
        let duration = observations.last()?.time_sec - t0;
        let dx = end_court.x - start_court.x;
        let dy = end_court.y - start_court.y;
        let horiz_dist = (dx * dx + dy * dy).sqrt();
        if duration < 0.10 || horiz_dist < 1.0 {
            return None;
        }

        let rel_times: Vec<f64> = observations
            .iter()
            .map(|o| (o.time_sec - t0).clamp(0.0, 6.0))
            .collect();

        let is_high_arc = matches!(
            shot_type,
            ShotType::Clear | ShotType::Lift | ShotType::ServeDeep
        );
        let init_drag_l = if is_high_arc { 5.2 } else { 4.6 };
        let clamped_ratio = (horiz_dist / init_drag_l).clamp(0.08, 2.25);
        let v_horiz0 = (init_drag_l * (clamped_ratio.exp() - 1.0)) / duration;
        let dir_x = dx / horiz_dist.max(0.2);
        let dir_y = dy / horiz_dist.max(0.2);

        let init_vx0 = v_horiz0 * dir_x;
        let init_vy0 = v_horiz0 * dir_y;
        let (init_z0, init_vz0) = match shot_type {
            ShotType::Smash => (2.40, -4.2),
            ShotType::Drive => (1.50, 1.4),
            ShotType::Drop => (2.25, 1.2),
            ShotType::NetShot | ShotType::ServeShort => (1.15, 4.0),
            ShotType::Clear => (2.15, (0.5 * Self::GRAVITY * duration + 1.8 / duration).clamp(5.0, 24.0)),
            ShotType::Lift | ShotType::ServeDeep => {
                (1.10, (0.5 * Self::GRAVITY * duration + 1.8 / duration).clamp(5.0, 24.0))
            }
            ShotType::Unknown => (1.80, 2.0),
        };

        let crosses_net =
            (start_court.y - CourtConstants::NET_Y) * (end_court.y - CourtConstants::NET_Y) < 0.0;

        let mut params = [init_vx0, init_vy0, init_vz0, init_z0, init_drag_l];
        let lower_bounds = [-65.0, -110.0, -35.0, 0.35, 3.6];
        let upper_bounds = [65.0, 110.0, 40.0, 3.10, 6.2];
        let base_steps = [3.5, 6.0, 2.5, 0.25, 0.30];

        let eval_cost = |p: &[f64; 5]| -> f64 {
            let (vx, vy, vz, z0, drag_l) = (p[0], p[1], p[2], p[3], p[4]);
            let speed0 = (vx * vx + vy * vy + vz * vz).sqrt();
            if speed0 > 118.0 {
                return 1e6 + speed0;
            }
            let pts = Self::integrate_rk4(
                start_court.x,
                start_court.y,
                z0,
                vx,
                vy,
                vz,
                drag_l,
                &rel_times,
            );
            let mut reproj_sum = 0.0;
            let mut valid_proj = 0usize;
            let mut min_z = f64::INFINITY;
            let mut net_z: Option<f64> = None;

            for (i, pt) in pts.iter().enumerate() {
                if pt.z < min_z {
                    min_z = pt.z;
                }
                if i > 0
                    && (pts[i - 1].y - CourtConstants::NET_Y) * (pt.y - CourtConstants::NET_Y) <= 0.0
                {
                    let dy_span = (pt.y - pts[i - 1].y).abs();
                    let alpha = if dy_span > 1e-5 {
                        ((CourtConstants::NET_Y - pts[i - 1].y).abs() / dy_span).clamp(0.0, 1.0)
                    } else {
                        0.5
                    };
                    net_z = Some(pts[i - 1].z + (pt.z - pts[i - 1].z) * alpha);
                }
                if let Some(proj) = camera.project(pt.x, pt.y, pt.z) {
                    let err_px = proj.distance_to(observations[i].image);
                    const DELTA: f64 = 14.0;
                    let huber = if err_px <= DELTA {
                        0.5 * err_px * err_px / DELTA
                    } else {
                        err_px - 0.5 * DELTA
                    };
                    reproj_sum += huber;
                    valid_proj += 1;
                }
            }
            if valid_proj < 3 {
                return 1e5;
            }
            let norm_scale = court_pixel_height.max(120.0);
            let reproj_loss = (reproj_sum / (valid_proj as f64)) / (norm_scale * 0.04);

            let last_pt = pts.last().unwrap();
            let end_dx = last_pt.x - end_court.x;
            let end_dy = last_pt.y - end_court.y;
            let end_horiz_err = (end_dx * end_dx + end_dy * end_dy).sqrt();

            let mut phys_penalty = 0.0;
            if min_z < 0.05 && !is_terminal {
                phys_penalty += (0.05 - min_z) * 8.0;
            }
            if crosses_net {
                if let Some(nz) = net_z {
                    if nz < CourtConstants::NET_HEIGHT && !is_terminal {
                        phys_penalty += (CourtConstants::NET_HEIGHT - nz) * 6.0;
                    }
                }
            }
            reproj_loss + end_horiz_err * 1.15 + phys_penalty
        };

        let mut best_cost = eval_cost(&params);
        for round in 0..4 {
            let decay = 0.48_f64.powi(round);
            let mut improved = false;
            for d in 0..5 {
                let step = base_steps[d] * decay;
                for sign in [-1.0_f64, 1.0_f64] {
                    let mut cand = params;
                    cand[d] = (cand[d] + sign * step).clamp(lower_bounds[d], upper_bounds[d]);
                    let c = eval_cost(&cand);
                    if c < best_cost - 1e-5 {
                        best_cost = c;
                        params[d] = cand[d];
                        improved = true;
                    }
                }
            }
            if !improved && round >= 1 {
                break;
            }
        }

        const MAX_SAMPLE_OUT: usize = 24;
        let out_count = observations.len().min(MAX_SAMPLE_OUT);
        let smooth_times: Vec<f64> = (0..out_count)
            .map(|i| {
                if out_count > 1 {
                    duration * (i as f64) / ((out_count - 1) as f64)
                } else {
                    0.0
                }
            })
            .collect();

        let smooth_pts = Self::integrate_rk4(
            start_court.x,
            start_court.y,
            params[3],
            params[0],
            params[1],
            params[2],
            params[4],
            &smooth_times,
        );

        let eval_pts = Self::integrate_rk4(
            start_court.x,
            start_court.y,
            params[3],
            params[0],
            params[1],
            params[2],
            params[4],
            &rel_times,
        );

        let mut err_sum_px = 0.0;
        let mut err_cnt = 0usize;
        for (i, pt) in eval_pts.iter().enumerate() {
            if let Some(pr) = camera.project(pt.x, pt.y, pt.z) {
                err_sum_px += pr.distance_to(observations[i].image);
                err_cnt += 1;
            }
        }
        let avg_err_px = if err_cnt > 0 {
            err_sum_px / (err_cnt as f64)
        } else {
            999.0
        };

        let mut apex_z = 0.0_f64;
        let mut net_clearance: Option<f64> = None;
        for (i, pt) in smooth_pts.iter().enumerate() {
            if pt.z > apex_z {
                apex_z = pt.z;
            }
            if i > 0
                && (smooth_pts[i - 1].y - CourtConstants::NET_Y) * (pt.y - CourtConstants::NET_Y)
                    <= 0.0
            {
                let span = (pt.y - smooth_pts[i - 1].y).abs();
                let alpha = if span > 1e-5 {
                    ((CourtConstants::NET_Y - smooth_pts[i - 1].y).abs() / span).clamp(0.0, 1.0)
                } else {
                    0.5
                };
                let z_at_net = smooth_pts[i - 1].z + (pt.z - smooth_pts[i - 1].z) * alpha;
                net_clearance = Some(z_at_net - CourtConstants::NET_HEIGHT);
            }
        }

        let (vx0, vy0, vz0) = (params[0], params[1], params[2]);
        let horiz_v0 = (vx0 * vx0 + vy0 * vy0).sqrt();
        let total_v0 = (vx0 * vx0 + vy0 * vy0 + vz0 * vz0).sqrt();
        let elevation_deg = vz0.atan2(horiz_v0.max(0.1)).to_degrees();

        Some(Trajectory3DProfile {
            points_3d: smooth_pts,
            launch_speed_3d_kmh: (total_v0 * 3.6).clamp(20.0, 420.0),
            launch_elevation_deg: elevation_deg.clamp(-75.0, 82.0),
            apex_height_m: apex_z.clamp(0.2, 12.0),
            net_clearance_m: net_clearance.map(|v| v.clamp(-1.5, 8.0)),
            reprojection_error_px: avg_err_px,
            estimated_drag_length_m: params[4],
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::court::CourtCorners;

    #[test]
    fn monocular_camera_zero_ground_drift() {
        let corners = CourtCorners::from_array([
            Point2D::new(540.0, 220.0),
            Point2D::new(1380.0, 220.0),
            Point2D::new(1660.0, 940.0),
            Point2D::new(260.0, 940.0),
        ]);
        let mapper =
            CourtMapper::new(corners, CourtConstants::COURT_WIDTH, CourtConstants::COURT_LENGTH)
                .unwrap();
        let cam = MonocularCourtCamera::from_court_mapper(&mapper, 1920.0, 1080.0);

        // Verify z = 0 ground plane reprojection error is strictly 0.00 px across court corners
        let court_corners = [
            (0.0, 0.0, corners.top_left),
            (6.10, 0.0, corners.top_right),
            (6.10, 13.40, corners.bottom_right),
            (0.0, 13.40, corners.bottom_left),
        ];
        for (cx, cy, expected_px) in court_corners {
            let proj = cam.project(cx, cy, 0.0).unwrap();
            assert!(
                proj.distance_to(expected_px) < 1e-6,
                "ground drift too large: {}",
                proj.distance_to(expected_px)
            );
        }

        // Higher z must project upward (smaller image y)
        let g = cam.project(3.05, 6.70, 0.0).unwrap();
        let h = cam.project(3.05, 6.70, 2.5).unwrap();
        assert!(h.y < g.y);
    }

    #[test]
    fn solve_synthetic_smash_recovers_3d_profile() {
        let corners = CourtCorners::from_array([
            Point2D::new(540.0, 220.0),
            Point2D::new(1380.0, 220.0),
            Point2D::new(1660.0, 940.0),
            Point2D::new(260.0, 940.0),
        ]);
        let mapper =
            CourtMapper::new(corners, CourtConstants::COURT_WIDTH, CourtConstants::COURT_LENGTH)
                .unwrap();
        let cam = MonocularCourtCamera::from_court_mapper(&mapper, 1920.0, 1080.0);

        let times: Vec<f64> = (0..12).map(|i| i as f64 * 0.04).collect();
        let gt_pts = MonoTrack3DSolver::integrate_rk4(2.5, 3.5, 2.55, 2.5, 42.0, -5.5, 4.6, &times);
        let obs: Vec<Observation2D> = gt_pts
            .iter()
            .map(|p| Observation2D {
                time_sec: p.time_sec,
                image: cam.project(p.x, p.y, p.z).unwrap(),
            })
            .collect();

        let end = gt_pts.last().unwrap();
        let profile = MonoTrack3DSolver::solve_shot(
            &cam,
            &obs,
            Point2D::new(2.5, 3.5),
            Point2D::new(end.x, end.y),
            ShotType::Smash,
            false,
            720.0,
        )
        .unwrap();

        assert!(profile.reprojection_error_px < 10.0);
        assert!(profile.launch_speed_3d_kmh > 100.0);
        assert!(profile.net_clearance_m.is_some());
    }
}
