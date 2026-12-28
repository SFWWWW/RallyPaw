use std::collections::{BTreeMap, HashMap};

use serde::{Deserialize, Serialize};

use crate::court::{CourtConstants, CourtMapper, Point2D};
use crate::physics3d::{
    MonoTrack3DSolver, MonocularCourtCamera, Observation2D, Point3D, ShotType, Trajectory3DProfile,
};
use crate::protocol::{EntityV2, ExtensionsMap, FrameV2};

const DRAG_LENGTH_M: f64 = 4.6;

fn round_n(v: f64, factor: f64) -> f64 {
    (v * factor).round() / factor
}

fn dist2d(a: [f64; 2], b: [f64; 2]) -> f64 {
    let dx = a[0] - b[0];
    let dy = a[1] - b[1];
    (dx * dx + dy * dy).sqrt()
}

fn angle_between_deg(v1: [f64; 2], v2: [f64; 2]) -> f64 {
    let n1 = (v1[0] * v1[0] + v1[1] * v1[1]).sqrt();
    let n2 = (v2[0] * v2[0] + v2[1] * v2[1]).sqrt();
    if n1 < 1e-6 || n2 < 1e-6 {
        return 0.0;
    }
    let cos_v = ((v1[0] * v2[0] + v1[1] * v2[1]) / (n1 * n2)).clamp(-1.0, 1.0);
    cos_v.acos().to_degrees()
}

fn in_doubles_court(pt: [f64; 2]) -> bool {
    (0.0..=CourtConstants::COURT_WIDTH).contains(&pt[0])
        && (0.0..=CourtConstants::COURT_LENGTH).contains(&pt[1])
}

fn in_singles_court(pt: [f64; 2]) -> bool {
    let min_x = CourtConstants::SINGLES_MARGIN;
    let max_x = CourtConstants::COURT_WIDTH - CourtConstants::SINGLES_MARGIN;
    (min_x..=max_x).contains(&pt[0]) && (0.0..=CourtConstants::COURT_LENGTH).contains(&pt[1])
}

fn out_direction(pt: [f64; 2]) -> &'static str {
    if pt[1] < 0.0 {
        "out_top"
    } else if pt[1] > CourtConstants::COURT_LENGTH {
        "out_bottom"
    } else if pt[0] < 0.0 {
        "out_left"
    } else if pt[0] > CourtConstants::COURT_WIDTH {
        "out_right"
    } else {
        "in"
    }
}

fn grid_cell_index(pt: [f64; 2], half: &str) -> usize {
    let col = (((pt[0] / CourtConstants::COURT_WIDTH) * 3.0).floor() as isize).clamp(0, 2) as usize;
    let dist_from_net = if half == "upper" {
        (CourtConstants::NET_Y - pt[1]).max(0.0)
    } else {
        (pt[1] - CourtConstants::NET_Y).max(0.0)
    };
    let row = (((dist_from_net / CourtConstants::NET_Y) * 3.0).floor() as isize).clamp(0, 2) as usize;
    row * 3 + col
}

fn shot_type_str(st: ShotType) -> &'static str {
    match st {
        ShotType::ServeShort => "serve_short",
        ShotType::ServeDeep => "serve_deep",
        ShotType::Clear => "clear",
        ShotType::Drop => "drop",
        ShotType::Smash => "smash",
        ShotType::Drive => "drive",
        ShotType::Lift => "lift",
        ShotType::NetShot => "net_shot",
        ShotType::Unknown => "unknown",
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LandingZoneGridV2 {
    pub grid_counts: [u64; 9],
    pub grid_ratios: [f64; 9],
    pub spread_entropy: f64,
    pub in_singles_count: u64,
    pub in_doubles_count: u64,
    pub out_count: u64,
    pub out_directions: BTreeMap<String, u64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LandingZonesBundleV2 {
    pub overall: LandingZoneGridV2,
    pub upper_half: LandingZoneGridV2,
    pub lower_half: LandingZoneGridV2,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EntityRallyStatsV2 {
    pub distance_m: f64,
    pub avg_speed_mps: f64,
    pub max_speed_mps: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RallySummaryV2 {
    pub rally_id: u64,
    pub start_frame: u64,
    pub end_frame: u64,
    pub start_host_ts_us: i64,
    pub end_host_ts_us: i64,
    pub duration_sec: f64,
    pub hit_count: u64,
    pub winner_side: String,
    pub entity_stats: BTreeMap<String, EntityRallyStatsV2>,
    pub extensions: ExtensionsMap,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HitEventV2 {
    pub shot_id: String,
    pub rally_id: Option<u64>,
    pub frame_index: u64,
    pub host_ts_us: i64,
    pub camera_id: String,
    pub hitter_entity_id: String,
    pub hitter_side: String,
    pub ball_image: [f64; 2],
    pub hit_court: [f64; 2],
    pub player_positions: BTreeMap<String, [f64; 2]>,
    pub outbound_speed_px_s: f64,
    pub direction_change_deg: f64,
    pub confidence: f64,
    pub extensions: ExtensionsMap,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LandingPointV2 {
    pub court: [f64; 2],
    pub image: Option<[f64; 2]>,
    pub target_half: String,
    pub in_singles: bool,
    pub in_doubles: bool,
    pub is_terminal: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ShotSegmentV2 {
    pub shot_id: String,
    pub rally_id: Option<u64>,
    pub start_frame: u64,
    pub end_frame: u64,
    pub start_host_ts_us: i64,
    pub end_host_ts_us: i64,
    pub hitter_entity_id: String,
    pub hitter_side: String,
    pub shot_type: String,
    pub serve_zone: Option<u8>,
    pub is_cross_court: bool,
    pub is_terminal: bool,
    pub flight_duration_sec: f64,
    pub court_distance_m: f64,
    pub avg_court_speed_mps: f64,
    pub arc_ratio: f64,
    pub shot_confidence: f64,
    pub estimated_launch_speed_kmh: Option<f64>,
    pub avg_flight_speed_kmh: Option<f64>,
    pub speed_confidence: f64,
    pub court_points: Vec<[f64; 2]>,
    pub landing_point: Option<LandingPointV2>,
    pub trajectory_3d: Option<Trajectory3DProfile>,
    pub extensions: ExtensionsMap,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EntityTacticsV2 {
    pub court_side: String,
    pub avg_move_distance_m: f64,
    pub efficiency_score: f64,
    pub step_directness: f64,
    pub arrival_quality: f64,
    pub shot_type_counts: BTreeMap<String, u64>,
    pub avg_launch_speed_kmh: Option<f64>,
    pub avg_net_clearance_m: Option<f64>,
    pub extensions: ExtensionsMap,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BiomechanicsSampleV2 {
    pub shot_id: String,
    pub frame_index: u64,
    pub host_ts_us: i64,
    pub entity_id: String,
    pub court_side: String,
    pub shot_type: String,
    pub dominant_hand: String,
    pub elbow_extension_deg: Option<f64>,
    pub contact_height_ratio: Option<f64>,
    pub forearm_snap_vel_deg_s: Option<f64>,
    pub torso_rotation_deg: Option<f64>,
    pub preparation_ready: bool,
    pub overall_score: f64,
    pub tips: Vec<String>,
    pub used_full_keypoints: bool,
    pub extensions: ExtensionsMap,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BiomechanicsEntitySummaryV2 {
    pub sample_count: u64,
    pub avg_overall_score: f64,
    pub avg_elbow_extension_deg: Option<f64>,
    pub avg_contact_height_ratio: Option<f64>,
    pub avg_forearm_snap_vel_deg_s: Option<f64>,
    pub preparation_ready_ratio: Option<f64>,
    pub top_tips: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BiomechanicsBundleV2 {
    pub samples: Vec<BiomechanicsSampleV2>,
    pub by_entity: BTreeMap<String, BiomechanicsEntitySummaryV2>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AnalyticsSummaryV2 {
    pub total_rallies: u64,
    pub total_hits: u64,
    pub total_shots: u64,
    pub overall_spread_entropy: f64,
    pub avg_launch_speed_kmh: Option<f64>,
    pub max_launch_speed_kmh: Option<f64>,
    pub avg_net_clearance_m: Option<f64>,
    pub extensions: ExtensionsMap,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AnalyticsV2 {
    pub protocol_version: String,
    pub session_id: String,
    pub match_format: String,
    pub summary: AnalyticsSummaryV2,
    pub rallies: Vec<RallySummaryV2>,
    pub hits: Vec<HitEventV2>,
    pub shots: Vec<ShotSegmentV2>,
    pub landing_zones: LandingZonesBundleV2,
    pub entity_tactics: BTreeMap<String, EntityTacticsV2>,
    pub biomechanics: BiomechanicsBundleV2,
    pub extensions: ExtensionsMap,
}

fn build_landing_grid(landings: &[LandingPointV2]) -> LandingZoneGridV2 {
    let mut counts = [0_u64; 9];
    let mut in_s = 0_u64;
    let mut in_d = 0_u64;
    let mut out_c = 0_u64;
    let mut out_dirs: BTreeMap<String, u64> = BTreeMap::new();

    for lp in landings {
        if lp.in_singles {
            in_s += 1;
        }
        if lp.in_doubles {
            in_d += 1;
        } else {
            out_c += 1;
            *out_dirs.entry(out_direction(lp.court).to_string()).or_insert(0) += 1;
        }
        let idx = grid_cell_index(lp.court, &lp.target_half);
        counts[idx] += 1;
    }

    let total: u64 = counts.iter().sum();
    let mut ratios = [0.0_f64; 9];
    let mut entropy = 0.0_f64;
    if total > 0 {
        for i in 0..9 {
            let r = round_n(counts[i] as f64 / total as f64, 10000.0);
            ratios[i] = r;
            if r > 0.0 {
                entropy -= r * r.log2();
            }
        }
    }

    LandingZoneGridV2 {
        grid_counts: counts,
        grid_ratios: ratios,
        spread_entropy: round_n(entropy, 10000.0),
        in_singles_count: in_s,
        in_doubles_count: in_d,
        out_count: out_c,
        out_directions: out_dirs,
    }
}

fn estimate_launch_speed_kmh(
    court_distance_m: f64,
    flight_duration_sec: f64,
) -> (Option<f64>, Option<f64>, f64) {
    if flight_duration_sec < 0.08 || court_distance_m < 0.8 {
        return (None, None, 0.0);
    }
    let clamped = (court_distance_m / DRAG_LENGTH_M).clamp(0.05, 2.3);
    let v0_mps = (DRAG_LENGTH_M * (clamped.exp() - 1.0)) / flight_duration_sec;
    let v0_kmh = (v0_mps * 3.6).clamp(25.0, 420.0);
    let avg_kmh = ((court_distance_m / flight_duration_sec) * 3.6).clamp(15.0, 320.0);
    let conf = (1.0 - (flight_duration_sec - 0.55).abs() * 0.25).clamp(0.35, 0.95);
    (
        Some(round_n(v0_kmh, 10.0)),
        Some(round_n(avg_kmh, 10.0)),
        round_n(conf, 1000.0),
    )
}

fn classify_shot(
    start_court: [f64; 2],
    end_court: [f64; 2],
    flight_sec: f64,
    arc_ratio: f64,
    is_first_in_rally: bool,
    launch_speed_kmh: Option<f64>,
) -> (ShotType, Option<u8>) {
    let dist = dist2d(start_court, end_court);
    if is_first_in_rally {
        let target_depth = (end_court[1] - CourtConstants::NET_Y).abs();
        let center_dx = (end_court[0] - CourtConstants::COURT_WIDTH * 0.5).abs();
        if target_depth < 3.4 {
            let zone = if center_dx < 0.85 {
                1
            } else if center_dx < 1.85 {
                2
            } else {
                3
            };
            return (ShotType::ServeShort, Some(zone));
        }
        let zone = if center_dx < 1.4 { 5 } else { 4 };
        return (ShotType::ServeDeep, Some(zone));
    }

    let start_depth = (start_court[1] - CourtConstants::NET_Y).abs();
    let end_depth = (end_court[1] - CourtConstants::NET_Y).abs();
    let speed = launch_speed_kmh.unwrap_or(120.0);

    if start_depth < 2.6 && end_depth < 2.6 {
        (ShotType::NetShot, None)
    } else if start_depth < 3.0 && end_depth > 4.2 {
        (ShotType::Lift, None)
    } else if start_depth > 3.6 && end_depth < 2.8 && speed < 175.0 {
        (ShotType::Drop, None)
    } else if speed >= 195.0 && arc_ratio < 0.16 && flight_sec < 0.65 {
        (ShotType::Smash, None)
    } else if arc_ratio < 0.12 && dist > 4.0 && speed >= 140.0 {
        (ShotType::Drive, None)
    } else if end_depth > 4.0 && (arc_ratio >= 0.16 || flight_sec >= 0.75) {
        (ShotType::Clear, None)
    } else {
        (ShotType::Drive, None)
    }
}

fn joint_angle_deg(a: [f64; 3], b: [f64; 3], c: [f64; 3]) -> Option<f64> {
    if a[2] < 0.2 || b[2] < 0.2 || c[2] < 0.2 {
        return None;
    }
    Some(angle_between_deg([a[0] - b[0], a[1] - b[1]], [c[0] - b[0], c[1] - b[1]]))
}

fn analyze_biomechanics(
    hits: &[HitEventV2],
    shots_by_id: &HashMap<&str, &ShotSegmentV2>,
    frames_by_idx: &HashMap<u64, &FrameV2>,
    fps: f64,
) -> BiomechanicsBundleV2 {
    let safe_fps = if fps > 0.0 { fps } else { 30.0 };
    let mut samples: Vec<BiomechanicsSampleV2> = Vec::with_capacity(hits.len());
    let mut grouped: BTreeMap<String, Vec<usize>> = BTreeMap::new();

    for hit in hits {
        let shot_type = shots_by_id
            .get(hit.shot_id.as_str())
            .map(|s| s.shot_type.clone())
            .unwrap_or_else(|| "unknown".to_string());

        let start_f = hit.frame_index.saturating_sub(6);
        let end_f = hit.frame_index + 4;
        let mut window_entities: Vec<(u64, &EntityV2)> = Vec::new();
        for fi in start_f..=end_f {
            if let Some(fr) = frames_by_idx.get(&fi) {
                if let Some(ent) = fr.entities.iter().find(|e| e.entity_id == hit.hitter_entity_id) {
                    window_entities.push((fi, ent));
                }
            }
        }

        let pivot = window_entities
            .iter()
            .min_by_key(|(fi, _)| fi.abs_diff(hit.frame_index))
            .copied();

        let used_full = pivot
            .and_then(|(_, e)| e.keypoints.as_ref())
            .map(|k| k.len() >= 17)
            .unwrap_or(false);

        let mut dominant = "unknown".to_string();
        let mut elbow_deg: Option<f64> = None;
        let mut height_ratio: Option<f64> = None;
        let mut snap_vel: Option<f64> = None;
        let mut torso_deg: Option<f64> = None;
        let mut prep_ready = true;

        if used_full {
            if let Some((_, p_ent)) = pivot {
                let kps = p_ent.keypoints.as_ref().unwrap();
                let lw = kps[9];
                let rw = kps[10];
                let ld = if lw[2] >= 0.2 {
                    dist2d([lw[0], lw[1]], hit.ball_image)
                } else {
                    1e9
                };
                let rd = if rw[2] >= 0.2 {
                    dist2d([rw[0], rw[1]], hit.ball_image)
                } else {
                    1e9
                };
                let is_right = rd <= ld;
                dominant = if is_right { "right" } else { "left" }.to_string();
                let (sh_i, el_i, wr_i) = if is_right { (6, 8, 10) } else { (5, 7, 9) };

                let mut best_elbow: Option<f64> = None;
                for &(fi, ent) in &window_entities {
                    if fi.abs_diff(hit.frame_index) > 1 {
                        continue;
                    }
                    if let Some(ek) = ent.keypoints.as_ref() {
                        if ek.len() >= 17 {
                            if let Some(ang) = joint_angle_deg(ek[sh_i], ek[el_i], ek[wr_i]) {
                                if best_elbow.map(|b| ang > b).unwrap_or(true) {
                                    best_elbow = Some(ang);
                                }
                            }
                        }
                    }
                }
                elbow_deg = best_elbow.map(|v| round_n(v, 10.0));

                let mut ankles = Vec::new();
                if kps[15][2] >= 0.2 {
                    ankles.push(kps[15][1]);
                }
                if kps[16][2] >= 0.2 {
                    ankles.push(kps[16][1]);
                }
                if !ankles.is_empty() && kps[0][2] >= 0.2 && kps[wr_i][2] >= 0.2 {
                    let ankle_y = ankles.iter().sum::<f64>() / (ankles.len() as f64);
                    let body_h = (ankle_y - kps[0][1]).max(20.0);
                    height_ratio = Some(round_n((ankle_y - kps[wr_i][1]) / body_h, 1000.0));
                }

                let mut forearm_series: Vec<(u64, f64)> = Vec::new();
                let mut min_sh_w = f64::INFINITY;
                let mut max_sh_w = 0.0_f64;
                let mut prep_checked = false;
                let mut prep_hit = false;

                for &(fi, ent) in &window_entities {
                    let Some(ek) = ent.keypoints.as_ref() else {
                        continue;
                    };
                    if ek.len() < 17 {
                        continue;
                    }
                    if ek[5][2] >= 0.2 && ek[6][2] >= 0.2 {
                        let sw = (ek[5][0] - ek[6][0]).abs();
                        if sw > 4.0 {
                            min_sh_w = min_sh_w.min(sw);
                            max_sh_w = max_sh_w.max(sw);
                        }
                    }
                    if fi >= hit.frame_index.saturating_sub(5) && fi <= hit.frame_index {
                        if ek[sh_i][2] >= 0.2 && ek[wr_i][2] >= 0.2 {
                            prep_checked = true;
                            if ek[wr_i][1] <= ek[sh_i][1] + 14.0 {
                                prep_hit = true;
                            }
                        }
                    }
                    if fi >= hit.frame_index.saturating_sub(4) && fi <= hit.frame_index + 1 {
                        if ek[el_i][2] >= 0.2 && ek[wr_i][2] >= 0.2 {
                            forearm_series.push((
                                fi,
                                (ek[wr_i][1] - ek[el_i][1]).atan2(ek[wr_i][0] - ek[el_i][0]),
                            ));
                        }
                    }
                }
                if prep_checked {
                    prep_ready = prep_hit;
                }
                for i in 1..forearm_series.len() {
                    let df = forearm_series[i].0.saturating_sub(forearm_series[i - 1].0);
                    if df == 0 {
                        continue;
                    }
                    let mut dtheta = (forearm_series[i].1 - forearm_series[i - 1].1).abs();
                    if dtheta > std::f64::consts::PI {
                        dtheta = 2.0 * std::f64::consts::PI - dtheta;
                    }
                    let vel = dtheta.to_degrees() / ((df as f64) / safe_fps);
                    if vel.is_finite() && snap_vel.map(|b| vel > b).unwrap_or(true) {
                        snap_vel = Some(round_n(vel, 10.0));
                    }
                }
                if max_sh_w > 8.0 && min_sh_w.is_finite() {
                    let cos_phi = (min_sh_w / max_sh_w).clamp(0.25, 0.995);
                    torso_deg = Some(round_n(cos_phi.acos().to_degrees().clamp(5.0, 70.0), 10.0));
                }
            }
        }

        let mut score = 72.0_f64;
        let mut tips: Vec<String> = Vec::new();
        if let Some(el) = elbow_deg {
            if el >= 150.0 {
                score += 10.0;
            } else {
                score -= 8.0;
                tips.push("tip_extend_elbow_higher".to_string());
            }
        }
        if let Some(hr) = height_ratio {
            if hr >= 1.10 {
                score += 8.0;
            } else if hr < 0.85 {
                score -= 6.0;
                tips.push("tip_raise_contact_point".to_string());
            }
        }
        if let Some(sv) = snap_vel {
            if sv >= 600.0 {
                score += 6.0;
            }
        }
        if !prep_ready {
            score -= 8.0;
            tips.push("tip_earlier_racket_preparation".to_string());
        }
        if tips.is_empty() {
            tips.push("tip_solid_stroke_mechanics".to_string());
        }
        score = round_n(score.clamp(0.0, 100.0), 10.0);

        let idx = samples.len();
        samples.push(BiomechanicsSampleV2 {
            shot_id: hit.shot_id.clone(),
            frame_index: hit.frame_index,
            host_ts_us: hit.host_ts_us,
            entity_id: hit.hitter_entity_id.clone(),
            court_side: hit.hitter_side.clone(),
            shot_type,
            dominant_hand: dominant,
            elbow_extension_deg: elbow_deg,
            contact_height_ratio: height_ratio,
            forearm_snap_vel_deg_s: snap_vel,
            torso_rotation_deg: torso_deg,
            preparation_ready: prep_ready,
            overall_score: score,
            tips,
            used_full_keypoints: used_full,
            extensions: BTreeMap::new(),
        });
        grouped.entry(hit.hitter_entity_id.clone()).or_default().push(idx);
    }

    let mut by_entity: BTreeMap<String, BiomechanicsEntitySummaryV2> = BTreeMap::new();
    for (eid, idxs) in grouped {
        let n = idxs.len() as f64;
        let avg_score = round_n(
            idxs.iter().map(|&i| samples[i].overall_score).sum::<f64>() / n,
            10.0,
        );
        let elbows: Vec<f64> = idxs.iter().filter_map(|&i| samples[i].elbow_extension_deg).collect();
        let heights: Vec<f64> = idxs.iter().filter_map(|&i| samples[i].contact_height_ratio).collect();
        let snaps: Vec<f64> = idxs.iter().filter_map(|&i| samples[i].forearm_snap_vel_deg_s).collect();
        let ready_cnt = idxs.iter().filter(|&&i| samples[i].preparation_ready).count();

        let mut tip_freq: HashMap<&str, usize> = HashMap::new();
        for &i in &idxs {
            for t in &samples[i].tips {
                *tip_freq.entry(t.as_str()).or_insert(0) += 1;
            }
        }
        let mut tip_vec: Vec<(&str, usize)> = tip_freq.into_iter().collect();
        tip_vec.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(b.0)));

        by_entity.insert(
            eid,
            BiomechanicsEntitySummaryV2 {
                sample_count: idxs.len() as u64,
                avg_overall_score: avg_score,
                avg_elbow_extension_deg: (!elbows.is_empty())
                    .then(|| round_n(elbows.iter().sum::<f64>() / elbows.len() as f64, 10.0)),
                avg_contact_height_ratio: (!heights.is_empty())
                    .then(|| round_n(heights.iter().sum::<f64>() / heights.len() as f64, 1000.0)),
                avg_forearm_snap_vel_deg_s: (!snaps.is_empty())
                    .then(|| round_n(snaps.iter().sum::<f64>() / snaps.len() as f64, 10.0)),
                preparation_ready_ratio: Some(round_n(ready_cnt as f64 / n, 1000.0)),
                top_tips: tip_vec.into_iter().take(3).map(|(k, _)| k.to_string()).collect(),
            },
        );
    }

    BiomechanicsBundleV2 { samples, by_entity }
}

/// Complete deterministic Protocol v2.0 session analytics engine (Rust Step 2 Single Source of Truth).
pub fn compute_session_analytics(
    session_id: &str,
    match_format: &str,
    frames: &mut [FrameV2],
    fps: f64,
    mapper: Option<&CourtMapper>,
    camera_3d: Option<&MonocularCourtCamera>,
    court_pixel_height: f64,
) -> AnalyticsV2 {
    if frames.is_empty() {
        return AnalyticsV2 {
            protocol_version: "2.0".to_string(),
            session_id: session_id.to_string(),
            match_format: match_format.to_string(),
            summary: AnalyticsSummaryV2 {
                total_rallies: 0,
                total_hits: 0,
                total_shots: 0,
                overall_spread_entropy: 0.0,
                avg_launch_speed_kmh: None,
                max_launch_speed_kmh: None,
                avg_net_clearance_m: None,
                extensions: BTreeMap::new(),
            },
            rallies: Vec::new(),
            hits: Vec::new(),
            shots: Vec::new(),
            landing_zones: LandingZonesBundleV2 {
                overall: build_landing_grid(&[]),
                upper_half: build_landing_grid(&[]),
                lower_half: build_landing_grid(&[]),
            },
            entity_tactics: BTreeMap::new(),
            biomechanics: BiomechanicsBundleV2 {
                samples: Vec::new(),
                by_entity: BTreeMap::new(),
            },
            extensions: BTreeMap::new(),
        };
    }

    let safe_fps = if fps > 0.0 { fps } else { 30.0 };

    // 1. Collect ball observations (index into `frames`, image_xy, court_xy)
    let mut ball_obs: Vec<(usize, [f64; 2], [f64; 2])> = Vec::new();
    for (i, f) in frames.iter().enumerate() {
        if let Some(b) = f.shuttlecocks.first() {
            let c2d = b.court_2d.or_else(|| {
                mapper.map(|m| {
                    let p = m.image_to_court(Point2D::new(b.image[0], b.image[1]), true);
                    [p.x, p.y]
                })
            });
            if let Some(c) = c2d {
                ball_obs.push((i, b.image, c));
            }
        }
    }

    // 2. Segment rallies by >1.5s visibility gap
    let mut rallies_raw: Vec<Vec<(usize, [f64; 2], [f64; 2])>> = Vec::new();
    let max_gap_us: i64 = 1_500_000;
    for item in ball_obs {
        let should_split = rallies_raw
            .last()
            .and_then(|r| r.last())
            .map(|prev| frames[item.0].host_ts_us - frames[prev.0].host_ts_us > max_gap_us)
            .unwrap_or(true);
        if should_split {
            rallies_raw.push(vec![item]);
        } else {
            rallies_raw.last_mut().unwrap().push(item);
        }
    }

    let mut hits: Vec<HitEventV2> = Vec::new();
    let mut shots: Vec<ShotSegmentV2> = Vec::new();
    let mut rallies: Vec<RallySummaryV2> = Vec::new();
    let mut all_landings: Vec<LandingPointV2> = Vec::new();
    let mut upper_landings: Vec<LandingPointV2> = Vec::new();
    let mut lower_landings: Vec<LandingPointV2> = Vec::new();

    let min_hit_gap_us: i64 = 250_000;

    for (r_ord, r_obs) in rallies_raw.iter().enumerate() {
        if r_obs.len() < 3 {
            continue;
        }
        let r_idx = (r_ord + 1) as u64;
        let r_start_f = frames[r_obs.first().unwrap().0].frame_index;
        let r_end_f = frames[r_obs.last().unwrap().0].frame_index;
        for f in frames.iter_mut() {
            if f.frame_index >= r_start_f && f.frame_index <= r_end_f {
                f.rally_id = Some(r_idx);
            }
        }

        // Detect hit indices within rally
        let mut hit_indices: Vec<usize> = vec![0];
        let mut last_hit_ts = frames[r_obs[0].0].host_ts_us;
        for i in 1..(r_obs.len() - 1) {
            let f_cur = &frames[r_obs[i].0];
            if f_cur.host_ts_us - last_hit_ts < min_hit_gap_us {
                continue;
            }
            let img_prev = r_obs[i - 1].1;
            let img_cur = r_obs[i].1;
            let img_next = r_obs[i + 1].1;
            let v_in = [img_cur[0] - img_prev[0], img_cur[1] - img_prev[1]];
            let v_out = [img_next[0] - img_cur[0], img_next[1] - img_cur[1]];
            let dt_out = ((frames[r_obs[i + 1].0].host_ts_us - f_cur.host_ts_us) as f64 / 1_000_000.0)
                .max(1.0 / safe_fps);
            let out_speed_px = (v_out[0] * v_out[0] + v_out[1] * v_out[1]).sqrt() / dt_out;
            let turn_deg = angle_between_deg(v_in, v_out);
            if turn_deg >= 50.0 && out_speed_px >= 90.0 {
                hit_indices.push(i);
                last_hit_ts = f_cur.host_ts_us;
            }
        }

        let mut rally_hits: Vec<HitEventV2> = Vec::with_capacity(hit_indices.len());
        for (h_ord, &obs_i) in hit_indices.iter().enumerate() {
            let f_cur = &frames[r_obs[obs_i].0];
            let img_cur = r_obs[obs_i].1;
            let court_cur = r_obs[obs_i].2;
            let shot_id = format!("shot_r{r_idx}_{:03}", h_ord + 1);

            let mut player_positions: BTreeMap<String, [f64; 2]> = BTreeMap::new();
            for e in &f_cur.entities {
                if let Some(fc) = e.foot_court {
                    player_positions.insert(e.entity_id.clone(), fc);
                }
            }

            let default_side = if court_cur[1] < CourtConstants::NET_Y {
                "upper"
            } else {
                "lower"
            };
            let mut hitter_entity_id = if default_side == "upper" {
                "player_u1".to_string()
            } else {
                "player_l1".to_string()
            };
            let mut hitter_side = default_side.to_string();
            let mut hit_court_corrected = court_cur;

            // Match hitter in 2D image space (immune to z-height ground-plane parallax)
            let img_anchor = |e: &EntityV2| -> Option<[f64; 2]> {
                if let Some(kps) = e.keypoints.as_ref() {
                    if kps.len() >= 11 {
                        let rw = kps[10];
                        let lw = kps[9];
                        let dr = if rw[2] >= 0.2 { dist2d([rw[0], rw[1]], img_cur) } else { 1e9 };
                        let dl = if lw[2] >= 0.2 { dist2d([lw[0], lw[1]], img_cur) } else { 1e9 };
                        if dr <= dl && dr < 1e8 {
                            return Some([rw[0], rw[1]]);
                        }
                        if dl < 1e8 {
                            return Some([lw[0], lw[1]]);
                        }
                    }
                }
                if let Some(b) = e.bbox {
                    return Some([0.5 * (b[0] + b[2]), 0.3 * b[1] + 0.7 * b[3]]);
                }
                e.foot_image
            };

            if let Some(closest) = f_cur.entities.iter().min_by(|a, b| {
                let da = img_anchor(a).map(|p| dist2d(p, img_cur)).unwrap_or(1e9);
                let db = img_anchor(b).map(|p| dist2d(p, img_cur)).unwrap_or(1e9);
                da.total_cmp(&db)
            }) {
                hitter_entity_id = closest.entity_id.clone();
                if closest.court_side != "unknown" {
                    hitter_side = closest.court_side.clone();
                }
                if let Some(fc) = closest.foot_court {
                    hit_court_corrected = fc;
                }
            }

            let (turn_deg, out_speed_px) = if obs_i > 0 && obs_i + 1 < r_obs.len() {
                let v_in = [img_cur[0] - r_obs[obs_i - 1].1[0], img_cur[1] - r_obs[obs_i - 1].1[1]];
                let v_out = [r_obs[obs_i + 1].1[0] - img_cur[0], r_obs[obs_i + 1].1[1] - img_cur[1]];
                let dt_out = ((frames[r_obs[obs_i + 1].0].host_ts_us - f_cur.host_ts_us) as f64
                    / 1_000_000.0)
                    .max(1.0 / safe_fps);
                (
                    round_n(angle_between_deg(v_in, v_out), 10.0),
                    round_n((v_out[0] * v_out[0] + v_out[1] * v_out[1]).sqrt() / dt_out, 10.0),
                )
            } else {
                (0.0, 0.0)
            };

            let hit_ev = HitEventV2 {
                shot_id,
                rally_id: Some(r_idx),
                frame_index: f_cur.frame_index,
                host_ts_us: f_cur.host_ts_us,
                camera_id: f_cur.camera_id.clone(),
                hitter_entity_id,
                hitter_side,
                ball_image: img_cur,
                hit_court: hit_court_corrected,
                player_positions,
                outbound_speed_px_s: out_speed_px,
                direction_change_deg: turn_deg,
                confidence: if turn_deg >= 50.0 { 0.88 } else { 0.72 },
                extensions: BTreeMap::new(),
            };
            rally_hits.push(hit_ev.clone());
            hits.push(hit_ev);
        }

        // Build shot trajectory segments + Rust MonoTrack 3D physics
        for (idx_h, hit_ev) in rally_hits.iter().enumerate() {
            let start_i = hit_indices[idx_h];
            let is_terminal = idx_h + 1 == rally_hits.len();
            let end_i = if is_terminal {
                r_obs.len() - 1
            } else {
                hit_indices[idx_h + 1]
            };
            if end_i <= start_i {
                continue;
            }
            let seg_obs = &r_obs[start_i..=end_i];
            let f_start = &frames[seg_obs[0].0];
            let f_end = &frames[seg_obs.last().unwrap().0];
            let start_court = hit_ev.hit_court;
            let end_img = seg_obs.last().unwrap().1;
            let end_court = if !is_terminal {
                rally_hits[idx_h + 1].hit_court
            } else {
                seg_obs.last().unwrap().2
            };

            let flight_sec = ((f_end.host_ts_us - f_start.host_ts_us) as f64 / 1_000_000.0).max(0.0);
            let court_dist = dist2d(start_court, end_court);
            let avg_mps = if flight_sec > 1e-3 {
                court_dist / flight_sec
            } else {
                0.0
            };
            let is_cross = (end_court[0] - start_court[0]).abs() >= 2.2;

            let min_y = seg_obs
                .iter()
                .map(|o| o.1[1])
                .fold(f64::INFINITY, f64::min);
            let chord_y = 0.5 * (seg_obs[0].1[1] + end_img[1]);
            let peak_lift_px = (chord_y - min_y).max(0.0);
            let span_px = dist2d(seg_obs[0].1, end_img).max(20.0);
            let arc_ratio = round_n(peak_lift_px / span_px, 1000.0);

            let (mut launch_kmh, avg_kmh, speed_conf) =
                estimate_launch_speed_kmh(court_dist, flight_sec);
            let (shot_type_enum, serve_zone) = classify_shot(
                start_court,
                end_court,
                flight_sec,
                arc_ratio,
                idx_h == 0,
                launch_kmh,
            );

            let mut traj_3d: Option<Trajectory3DProfile> = None;
            if let Some(cam) = camera_3d {
                if seg_obs.len() >= 4 {
                    let obs_2d: Vec<Observation2D> = seg_obs
                        .iter()
                        .map(|o| Observation2D {
                            time_sec: (frames[o.0].host_ts_us - f_start.host_ts_us) as f64
                                / 1_000_000.0,
                            image: Point2D::new(o.1[0], o.1[1]),
                        })
                        .collect();
                    if let Some(mut p3d) = MonoTrack3DSolver::solve_shot(
                        cam,
                        &obs_2d,
                        Point2D::new(start_court[0], start_court[1]),
                        Point2D::new(end_court[0], end_court[1]),
                        shot_type_enum,
                        is_terminal,
                        court_pixel_height,
                    ) {
                        p3d.launch_speed_3d_kmh = round_n(p3d.launch_speed_3d_kmh, 10.0);
                        p3d.launch_elevation_deg = round_n(p3d.launch_elevation_deg, 10.0);
                        p3d.apex_height_m = round_n(p3d.apex_height_m, 100.0);
                        p3d.net_clearance_m = p3d.net_clearance_m.map(|v| round_n(v, 100.0));
                        p3d.reprojection_error_px = round_n(p3d.reprojection_error_px, 100.0);
                        p3d.estimated_drag_length_m = round_n(p3d.estimated_drag_length_m, 100.0);
                        for pt in &mut p3d.points_3d {
                            *pt = Point3D {
                                x: round_n(pt.x, 1000.0),
                                y: round_n(pt.y, 1000.0),
                                z: round_n(pt.z, 1000.0),
                                time_sec: round_n(pt.time_sec, 10000.0),
                            };
                        }
                        if p3d.reprojection_error_px < 18.0 {
                            let fused = 0.5 * p3d.launch_speed_3d_kmh
                                + 0.5 * launch_kmh.unwrap_or(p3d.launch_speed_3d_kmh);
                            launch_kmh = Some(round_n(fused, 10.0));
                        }
                        traj_3d = Some(p3d);
                    }
                }
            }

            let target_half = if end_court[1] < CourtConstants::NET_Y {
                "upper"
            } else {
                "lower"
            };
            let landing = LandingPointV2 {
                court: end_court,
                image: Some(end_img),
                target_half: target_half.to_string(),
                in_singles: in_singles_court(end_court),
                in_doubles: in_doubles_court(end_court),
                is_terminal,
            };
            all_landings.push(landing.clone());
            if target_half == "upper" {
                upper_landings.push(landing.clone());
            } else {
                lower_landings.push(landing.clone());
            }

            shots.push(ShotSegmentV2 {
                shot_id: hit_ev.shot_id.clone(),
                rally_id: Some(r_idx),
                start_frame: f_start.frame_index,
                end_frame: f_end.frame_index,
                start_host_ts_us: f_start.host_ts_us,
                end_host_ts_us: f_end.host_ts_us,
                hitter_entity_id: hit_ev.hitter_entity_id.clone(),
                hitter_side: hit_ev.hitter_side.clone(),
                shot_type: shot_type_str(shot_type_enum).to_string(),
                serve_zone,
                is_cross_court: is_cross,
                is_terminal,
                flight_duration_sec: round_n(flight_sec, 1000.0),
                court_distance_m: round_n(court_dist, 100.0),
                avg_court_speed_mps: round_n(avg_mps, 100.0),
                arc_ratio,
                shot_confidence: 0.82,
                estimated_launch_speed_kmh: launch_kmh,
                avg_flight_speed_kmh: avg_kmh,
                speed_confidence: speed_conf,
                court_points: seg_obs.iter().map(|o| o.2).collect(),
                landing_point: Some(landing),
                trajectory_3d: traj_3d,
                extensions: BTreeMap::new(),
            });
        }

        // Per-entity movement stats inside the rally
        let mut ent_dists: BTreeMap<String, f64> = BTreeMap::new();
        let mut ent_speeds: BTreeMap<String, Vec<f64>> = BTreeMap::new();
        let mut ent_prev: HashMap<String, [f64; 2]> = HashMap::new();

        for f in frames.iter() {
            if f.frame_index < r_start_f || f.frame_index > r_end_f {
                continue;
            }
            for e in &f.entities {
                if let Some(fc) = e.foot_court {
                    if let Some(&prev) = ent_prev.get(&e.entity_id) {
                        let step = dist2d(prev, fc);
                        if (0.05..=2.5).contains(&step) {
                            *ent_dists.entry(e.entity_id.clone()).or_insert(0.0) += step;
                        }
                    }
                    ent_prev.insert(e.entity_id.clone(), fc);
                }
                if let Some(spd) = e.speed_mps {
                    ent_speeds.entry(e.entity_id.clone()).or_default().push(spd);
                }
            }
        }

        let mut entity_stats: BTreeMap<String, EntityRallyStatsV2> = BTreeMap::new();
        let mut all_eids: Vec<String> = ent_dists
            .keys()
            .chain(ent_speeds.keys())
            .cloned()
            .collect();
        all_eids.sort();
        all_eids.dedup();
        for eid in all_eids {
            let d = ent_dists.get(&eid).copied().unwrap_or(0.0);
            let spds = ent_speeds.get(&eid);
            let avg_s = spds
                .filter(|v| !v.is_empty())
                .map(|v| v.iter().sum::<f64>() / v.len() as f64)
                .unwrap_or(0.0);
            let max_s = spds
                .filter(|v| !v.is_empty())
                .map(|v| v.iter().copied().fold(0.0_f64, f64::max))
                .unwrap_or(0.0);
            entity_stats.insert(
                eid,
                EntityRallyStatsV2 {
                    distance_m: round_n(d, 100.0),
                    avg_speed_mps: round_n(avg_s, 100.0),
                    max_speed_mps: round_n(max_s, 100.0),
                },
            );
        }

        let start_ts = frames[r_obs.first().unwrap().0].host_ts_us;
        let end_ts = frames[r_obs.last().unwrap().0].host_ts_us;
        rallies.push(RallySummaryV2 {
            rally_id: r_idx,
            start_frame: r_start_f,
            end_frame: r_end_f,
            start_host_ts_us: start_ts,
            end_host_ts_us: end_ts,
            duration_sec: round_n(((end_ts - start_ts) as f64 / 1_000_000.0).max(0.0), 1000.0),
            hit_count: rally_hits.len() as u64,
            winner_side: "unknown".to_string(),
            entity_stats,
            extensions: BTreeMap::new(),
        });
    }

    // 3. Landing zones & entity tactics
    let landing_zones = LandingZonesBundleV2 {
        overall: build_landing_grid(&all_landings),
        upper_half: build_landing_grid(&upper_landings),
        lower_half: build_landing_grid(&lower_landings),
    };

    let mut shots_by_entity: BTreeMap<String, Vec<&ShotSegmentV2>> = BTreeMap::new();
    let mut side_by_entity: HashMap<String, String> = HashMap::new();
    for s in &shots {
        shots_by_entity.entry(s.hitter_entity_id.clone()).or_default().push(s);
        side_by_entity.insert(s.hitter_entity_id.clone(), s.hitter_side.clone());
    }

    let mut entity_tactics: BTreeMap<String, EntityTacticsV2> = BTreeMap::new();
    for (eid, eshots) in shots_by_entity {
        let mut type_counts: BTreeMap<String, u64> = BTreeMap::new();
        let mut speeds: Vec<f64> = Vec::new();
        let mut clears: Vec<f64> = Vec::new();
        for s in &eshots {
            *type_counts.entry(s.shot_type.clone()).or_insert(0) += 1;
            if let Some(sp) = s.estimated_launch_speed_kmh {
                speeds.push(sp);
            }
            if let Some(nc) = s.trajectory_3d.as_ref().and_then(|t| t.net_clearance_m) {
                clears.push(nc);
            }
        }
        let total_dist: f64 = rallies
            .iter()
            .filter_map(|r| r.entity_stats.get(&eid).map(|es| es.distance_m))
            .sum();
        let avg_move = round_n(total_dist / (eshots.len().max(1) as f64), 100.0);
        entity_tactics.insert(
            eid.clone(),
            EntityTacticsV2 {
                court_side: side_by_entity
                    .get(&eid)
                    .cloned()
                    .unwrap_or_else(|| "unknown".to_string()),
                avg_move_distance_m: avg_move,
                efficiency_score: round_n((90.0 - avg_move * 4.0).clamp(40.0, 98.0), 10.0),
                step_directness: 0.85,
                arrival_quality: 0.82,
                shot_type_counts: type_counts,
                avg_launch_speed_kmh: (!speeds.is_empty())
                    .then(|| round_n(speeds.iter().sum::<f64>() / speeds.len() as f64, 10.0)),
                avg_net_clearance_m: (!clears.is_empty())
                    .then(|| round_n(clears.iter().sum::<f64>() / clears.len() as f64, 100.0)),
                extensions: BTreeMap::new(),
            },
        );
    }

    // 4. Biomechanics using full 17-keypoint frame stream
    let shots_by_id: HashMap<&str, &ShotSegmentV2> =
        shots.iter().map(|s| (s.shot_id.as_str(), s)).collect();
    let frames_by_idx: HashMap<u64, &FrameV2> = frames.iter().map(|f| (f.frame_index, f)).collect();
    let biomechanics = analyze_biomechanics(&hits, &shots_by_id, &frames_by_idx, safe_fps);

    // 5. Summary
    let all_speeds: Vec<f64> = shots
        .iter()
        .filter_map(|s| s.estimated_launch_speed_kmh)
        .collect();
    let all_clears: Vec<f64> = shots
        .iter()
        .filter_map(|s| s.trajectory_3d.as_ref().and_then(|t| t.net_clearance_m))
        .collect();
    let summary = AnalyticsSummaryV2 {
        total_rallies: rallies.len() as u64,
        total_hits: hits.len() as u64,
        total_shots: shots.len() as u64,
        overall_spread_entropy: landing_zones.overall.spread_entropy,
        avg_launch_speed_kmh: (!all_speeds.is_empty())
            .then(|| round_n(all_speeds.iter().sum::<f64>() / all_speeds.len() as f64, 10.0)),
        max_launch_speed_kmh: (!all_speeds.is_empty()).then(|| {
            round_n(
                all_speeds.iter().copied().fold(0.0_f64, f64::max),
                10.0,
            )
        }),
        avg_net_clearance_m: (!all_clears.is_empty())
            .then(|| round_n(all_clears.iter().sum::<f64>() / all_clears.len() as f64, 100.0)),
        extensions: BTreeMap::new(),
    };

    AnalyticsV2 {
        protocol_version: "2.0".to_string(),
        session_id: session_id.to_string(),
        match_format: match_format.to_string(),
        summary,
        rallies,
        hits,
        shots,
        landing_zones,
        entity_tactics,
        biomechanics,
        extensions: BTreeMap::new(),
    }
}
