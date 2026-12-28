use std::collections::{BTreeMap, HashSet};

use serde::{Deserialize, Serialize};

use crate::court::{CourtConstants, CourtMapper, Point2D};
use crate::protocol::{EntityV2, ShuttlecockV2};

pub const MAX_HUMAN_SPEED_MPS: f64 = 8.0;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PoseDetectionInput {
    pub bbox: [f64; 4],
    pub confidence: f64,
    pub keypoints: Vec<[f64; 3]>,
    #[serde(default = "default_kp_schema")]
    pub keypoint_schema: String,
}

fn default_kp_schema() -> String {
    "coco17".to_string()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BallDetectionInput {
    pub center: [f64; 2],
    pub bbox: [f64; 4],
    pub confidence: f64,
}

#[derive(Debug, Clone)]
struct TrackState {
    entity_id: String,
    court_side: String,
    last_court: Point2D,
    last_ts_us: i64,
}

fn extract_foot_point(det: &PoseDetectionInput) -> Point2D {
    if det.keypoints.len() >= 17 {
        let la = det.keypoints[15];
        let ra = det.keypoints[16];
        let la_ok = la[2] >= 0.25;
        let ra_ok = ra[2] >= 0.25;
        if la_ok && ra_ok {
            return Point2D::new(0.5 * (la[0] + ra[0]), 0.5 * (la[1] + ra[1]));
        }
        if la_ok {
            return Point2D::new(la[0], la[1]);
        }
        if ra_ok {
            return Point2D::new(ra[0], ra[1]);
        }
    }
    Point2D::new(0.5 * (det.bbox[0] + det.bbox[2]), det.bbox[3])
}

fn round_n(v: f64, factor: f64) -> f64 {
    (v * factor).round() / factor
}

/// Rust deterministic multi-entity tracker supporting singles (2 players) and doubles (4 players).
#[derive(Debug, Clone)]
pub struct MultiEntityPlayerTracker {
    mapper: CourtMapper,
    match_format: String,
    court_margin_m: f64,
    max_per_side: usize,
    tracks: BTreeMap<u64, TrackState>,
    next_track_id: u64,
}

impl MultiEntityPlayerTracker {
    pub fn new(mapper: CourtMapper, match_format: &str, court_margin_m: f64) -> Self {
        let max_per_side = if match_format == "doubles" { 2 } else { 1 };
        Self {
            mapper,
            match_format: match_format.to_string(),
            court_margin_m,
            max_per_side,
            tracks: BTreeMap::new(),
            next_track_id: 1,
        }
    }

    pub fn update(
        &mut self,
        poses: &[PoseDetectionInput],
        _frame_index: u64,
        host_ts_us: i64,
    ) -> Vec<EntityV2> {
        let mut candidates: Vec<(&PoseDetectionInput, Point2D, Point2D, &'static str)> = Vec::new();
        for det in poses {
            let foot_img = extract_foot_point(det);
            if !self
                .mapper
                .is_image_point_on_court(foot_img, self.court_margin_m)
            {
                continue;
            }
            let foot_court = self.mapper.image_to_court(foot_img, true);
            let side = if foot_court.y < CourtConstants::NET_Y {
                "upper"
            } else {
                "lower"
            };
            candidates.push((det, foot_img, foot_court, side));
        }

        let mut selected: Vec<(&PoseDetectionInput, Point2D, Point2D, &'static str)> = Vec::new();
        for side in ["upper", "lower"] {
            let mut side_cands: Vec<_> = candidates
                .iter()
                .copied()
                .filter(|c| c.3 == side)
                .collect();
            side_cands.sort_by(|a, b| {
                b.0.confidence
                    .total_cmp(&a.0.confidence)
                    .then_with(|| {
                        (a.2.x - CourtConstants::COURT_WIDTH * 0.5)
                            .abs()
                            .total_cmp(&(b.2.x - CourtConstants::COURT_WIDTH * 0.5).abs())
                    })
            });
            selected.extend(side_cands.into_iter().take(self.max_per_side));
        }

        let mut used_tracks: HashSet<u64> = HashSet::new();
        let mut entities: Vec<EntityV2> = Vec::with_capacity(selected.len());

        for (det, foot_img, foot_court, side) in selected {
            let mut best_tid: Option<u64> = None;
            let mut best_dist = 2.8_f64;
            for (&tid, st) in &self.tracks {
                if used_tracks.contains(&tid) || st.court_side != side {
                    continue;
                }
                let dist = foot_court.distance_to(st.last_court);
                if dist < best_dist {
                    best_dist = dist;
                    best_tid = Some(tid);
                }
            }

            let (track_id, entity_id, vel, speed_mps) = if let Some(tid) = best_tid {
                let st = self.tracks.get_mut(&tid).unwrap();
                let dt = ((host_ts_us - st.last_ts_us) as f64 / 1_000_000.0).max(1e-3);
                let vx = (foot_court.x - st.last_court.x) / dt;
                let vy = (foot_court.y - st.last_court.y) / dt;
                let spd = (vx * vx + vy * vy).sqrt();
                let (v_out, s_out) = if spd <= MAX_HUMAN_SPEED_MPS {
                    (
                        Some([round_n(vx, 1000.0), round_n(vy, 1000.0)]),
                        Some(round_n(spd, 1000.0)),
                    )
                } else {
                    (Some([0.0, 0.0]), Some(0.0))
                };
                st.last_court = foot_court;
                st.last_ts_us = host_ts_us;
                used_tracks.insert(tid);
                (tid, st.entity_id.clone(), v_out, s_out)
            } else {
                let tid = self.next_track_id;
                self.next_track_id += 1;
                let prefix = if side == "upper" { "u" } else { "l" };
                let slot_idx = self
                    .tracks
                    .values()
                    .filter(|t| t.court_side == side)
                    .count()
                    + 1;
                let eid = format!("player_{prefix}{slot_idx}");
                self.tracks.insert(
                    tid,
                    TrackState {
                        entity_id: eid.clone(),
                        court_side: side.to_string(),
                        last_court: foot_court,
                        last_ts_us: host_ts_us,
                    },
                );
                used_tracks.insert(tid);
                (tid, eid, None, None)
            };

            entities.push(EntityV2 {
                entity_id,
                track_id,
                kind: "player".to_string(),
                court_side: side.to_string(),
                team_id: Some(format!("team_{side}")),
                role: if self.match_format == "singles" {
                    "singles".to_string()
                } else {
                    "unknown".to_string()
                },
                confidence: det.confidence.clamp(0.0, 1.0),
                bbox: Some(det.bbox),
                foot_image: Some([round_n(foot_img.x, 100.0), round_n(foot_img.y, 100.0)]),
                foot_court: Some([foot_court.x, foot_court.y]),
                velocity_court: vel,
                speed_mps,
                keypoint_schema: Some(det.keypoint_schema.clone()),
                keypoints: Some(det.keypoints.clone()),
                extensions: BTreeMap::new(),
            });
        }

        if self.match_format == "doubles" {
            for side in ["upper", "lower"] {
                let mut idxs: Vec<usize> = entities
                    .iter()
                    .enumerate()
                    .filter(|(_, e)| e.court_side == side && e.foot_court.is_some())
                    .map(|(i, _)| i)
                    .collect();
                idxs.sort_by(|&a, &b| {
                    let ya = (entities[a].foot_court.unwrap()[1] - CourtConstants::NET_Y).abs();
                    let yb = (entities[b].foot_court.unwrap()[1] - CourtConstants::NET_Y).abs();
                    ya.total_cmp(&yb)
                });
                if idxs.len() == 2 {
                    entities[idxs[0]].role = "doubles_front".to_string();
                    entities[idxs[1]].role = "doubles_back".to_string();
                } else if idxs.len() == 1 {
                    let dist_net =
                        (entities[idxs[0]].foot_court.unwrap()[1] - CourtConstants::NET_Y).abs();
                    entities[idxs[0]].role = if dist_net < 3.0 {
                        "doubles_front".to_string()
                    } else {
                        "doubles_back".to_string()
                    };
                }
            }
        }

        entities.sort_by(|a, b| {
            a.court_side
                .cmp(&b.court_side)
                .then_with(|| a.entity_id.cmp(&b.entity_id))
        });
        entities
    }
}

/// Rust velocity-predicted gated shuttlecock tracker.
#[derive(Debug, Clone)]
pub struct ShuttlecockTracker {
    mapper: CourtMapper,
    max_jump_px: f64,
    max_missing_frames: usize,
    last_img: Option<Point2D>,
    last_vel_px: Point2D,
    missing_count: usize,
}

impl ShuttlecockTracker {
    pub fn new(mapper: CourtMapper, max_jump_px: f64, max_missing_frames: usize) -> Self {
        Self {
            mapper,
            max_jump_px,
            max_missing_frames,
            last_img: None,
            last_vel_px: Point2D::new(0.0, 0.0),
            missing_count: 0,
        }
    }

    pub fn update(&mut self, detections: &[BallDetectionInput]) -> Vec<ShuttlecockV2> {
        let mut chosen: Option<&BallDetectionInput> = None;
        if !detections.is_empty() {
            if let Some(last) = self.last_img {
                let pred = Point2D::new(last.x + self.last_vel_px.x, last.y + self.last_vel_px.y);
                let mut best_score = f64::NEG_INFINITY;
                for det in detections {
                    let pt = Point2D::new(det.center[0], det.center[1]);
                    let dist = pt.distance_to(pred);
                    if dist > self.max_jump_px && self.missing_count < self.max_missing_frames {
                        continue;
                    }
                    let score = det.confidence * 200.0 - dist;
                    if score > best_score {
                        best_score = score;
                        chosen = Some(det);
                    }
                }
            } else {
                chosen = Some(&detections[0]);
            }
        }

        let Some(det) = chosen else {
            self.missing_count += 1;
            if self.missing_count > self.max_missing_frames {
                self.last_img = None;
                self.last_vel_px = Point2D::new(0.0, 0.0);
            }
            return Vec::new();
        };

        let cur = Point2D::new(det.center[0], det.center[1]);
        if let Some(last) = self.last_img {
            self.last_vel_px = Point2D::new(cur.x - last.x, cur.y - last.y);
        }
        self.last_img = Some(cur);
        self.missing_count = 0;

        let court_2d = self.mapper.image_to_court(cur, true);
        vec![ShuttlecockV2 {
            track_id: 0,
            image: [round_n(cur.x, 100.0), round_n(cur.y, 100.0)],
            bbox: Some(det.bbox),
            court_2d: Some([court_2d.x, court_2d.y]),
            world_3d: None,
            confidence: det.confidence.clamp(0.0, 1.0),
            is_interpolated: false,
            extensions: BTreeMap::new(),
        }]
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::court::CourtCorners;

    fn sample_pose(u: f64, v: f64) -> PoseDetectionInput {
        let mut kps = vec![[u, v - 100.0, 0.9]; 17];
        kps[15] = [u - 8.0, v, 0.95];
        kps[16] = [u + 8.0, v, 0.95];
        PoseDetectionInput {
            bbox: [u - 25.0, v - 140.0, u + 25.0, v],
            confidence: 0.95,
            keypoints: kps,
            keypoint_schema: "coco17".into(),
        }
    }

    #[test]
    fn doubles_tracker_assigns_four_players_and_front_back_roles() {
        let corners = CourtCorners::from_array([
            Point2D::new(320.0, 120.0),
            Point2D::new(960.0, 120.0),
            Point2D::new(1140.0, 640.0),
            Point2D::new(140.0, 640.0),
        ]);
        let mapper =
            CourtMapper::new(corners, CourtConstants::COURT_WIDTH, CourtConstants::COURT_LENGTH)
                .unwrap();
        let mut tracker = MultiEntityPlayerTracker::new(mapper.clone(), "doubles", 0.85);

        let pts = [(2.0, 4.0), (4.5, 1.5), (2.2, 9.0), (4.2, 11.8)];
        let poses: Vec<_> = pts
            .iter()
            .map(|&(x, y)| {
                let p = mapper.court_to_image(Point2D::new(x, y), false);
                sample_pose(p.x, p.y)
            })
            .collect();

        let ents = tracker.update(&poses, 0, 1_000_000);
        assert_eq!(ents.len(), 4);
        let front_cnt = ents.iter().filter(|e| e.role == "doubles_front").count();
        let back_cnt = ents.iter().filter(|e| e.role == "doubles_back").count();
        assert_eq!(front_cnt, 2);
        assert_eq!(back_cnt, 2);
    }
}
