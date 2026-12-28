"""Protocol v2.0 tactical, aerodynamic speed, MonoTrack 3D, and 17-keypoint biomechanics engine."""

from __future__ import annotations

import math
from collections import Counter, defaultdict

import rallypaw_core

from rallypaw_engine.models.v2 import (
    AnalyticsSummaryV2,
    AnalyticsV2,
    BiomechanicsBundleV2,
    BiomechanicsEntitySummaryV2,
    BiomechanicsSampleV2,
    CourtSide,
    EntityRallyStatsV2,
    EntityTacticsV2,
    EntityV2,
    FrameV2,
    HitEventV2,
    LandingPointV2,
    LandingZoneGridV2,
    LandingZonesBundleV2,
    MatchFormat,
    Point3DSampleV2,
    RallySummaryV2,
    ShotSegmentV2,
    ShotType,
    Trajectory3DProfileV2,
)

COURT_WIDTH_M = 6.10
COURT_LENGTH_M = 13.40
SINGLES_MARGIN_M = 0.46
NET_Y_M = COURT_LENGTH_M * 0.5
DRAG_LENGTH_M = 4.6


def _dist2d(a: tuple[float, float], b: tuple[float, float]) -> float:
    return math.hypot(a[0] - b[0], a[1] - b[1])


def _angle_between_deg(v1: tuple[float, float], v2: tuple[float, float]) -> float:
    n1 = math.hypot(v1[0], v1[1])
    n2 = math.hypot(v2[0], v2[1])
    if n1 < 1e-6 or n2 < 1e-6:
        return 0.0
    cos_v = max(-1.0, min(1.0, (v1[0] * v2[0] + v1[1] * v2[1]) / (n1 * n2)))
    return math.degrees(math.acos(cos_v))


def _in_doubles_court(pt: tuple[float, float]) -> bool:
    return 0.0 <= pt[0] <= COURT_WIDTH_M and 0.0 <= pt[1] <= COURT_LENGTH_M


def _in_singles_court(pt: tuple[float, float]) -> bool:
    return SINGLES_MARGIN_M <= pt[0] <= (COURT_WIDTH_M - SINGLES_MARGIN_M) and 0.0 <= pt[1] <= COURT_LENGTH_M


def _out_direction(pt: tuple[float, float]) -> str:
    if pt[1] < 0.0:
        return "out_top"
    if pt[1] > COURT_LENGTH_M:
        return "out_bottom"
    if pt[0] < 0.0:
        return "out_left"
    if pt[0] > COURT_WIDTH_M:
        return "out_right"
    return "in"


def _grid_cell_index(pt: tuple[float, float], half: CourtSide) -> int:
    # 3x3 grid per half-court: row 0=front(net), 1=mid, 2=back; col 0=left, 1=center, 2=right
    col = min(2, max(0, int((pt[0] / COURT_WIDTH_M) * 3.0)))
    if half == "upper":
        dist_from_net = max(0.0, NET_Y_M - pt[1])
    else:
        dist_from_net = max(0.0, pt[1] - NET_Y_M)
    row = min(2, max(0, int((dist_from_net / NET_Y_M) * 3.0)))
    return row * 3 + col


def _build_landing_grid(landings: list[LandingPointV2]) -> LandingZoneGridV2:
    counts = [0] * 9
    in_s = 0
    in_d = 0
    out_c = 0
    out_dirs: Counter[str] = Counter()
    for lp in landings:
        if lp.in_singles:
            in_s += 1
        if lp.in_doubles:
            in_d += 1
        else:
            out_c += 1
            out_dirs[_out_direction(lp.court)] += 1
        idx = _grid_cell_index(lp.court, lp.target_half)
        counts[idx] += 1
    total = sum(counts)
    ratios = [round(c / total, 4) if total > 0 else 0.0 for c in counts]
    entropy = 0.0
    for r in ratios:
        if r > 0.0:
            entropy -= r * math.log2(r)
    return LandingZoneGridV2(
        grid_counts=counts,
        grid_ratios=ratios,
        spread_entropy=round(entropy, 4),
        in_singles_count=in_s,
        in_doubles_count=in_d,
        out_count=out_c,
        out_directions=dict(out_dirs),
    )


def _classify_shot(
    start_court: tuple[float, float],
    end_court: tuple[float, float],
    flight_sec: float,
    arc_ratio: float,
    is_first_in_rally: bool,
    launch_speed_kmh: float | None,
) -> tuple[ShotType, int | None]:
    dist = _dist2d(start_court, end_court)
    if is_first_in_rally:
        target_depth = abs(end_court[1] - NET_Y_M)
        if target_depth < 3.4:
            # Zones 1..3 (short serve near T / mid / wide)
            center_dx = abs(end_court[0] - COURT_WIDTH_M * 0.5)
            zone = 1 if center_dx < 0.85 else (2 if center_dx < 1.85 else 3)
            return ("serve_short", zone)
        center_dx = abs(end_court[0] - COURT_WIDTH_M * 0.5)
        zone = 5 if center_dx < 1.4 else 4
        return ("serve_deep", zone)

    start_depth = abs(start_court[1] - NET_Y_M)
    end_depth = abs(end_court[1] - NET_Y_M)
    speed = launch_speed_kmh or 120.0

    if start_depth < 2.6 and end_depth < 2.6:
        return ("net_shot", None)
    if start_depth < 3.0 and end_depth > 4.2:
        return ("lift", None)
    if start_depth > 3.6 and end_depth < 2.8 and speed < 175.0:
        return ("drop", None)
    if speed >= 195.0 and arc_ratio < 0.16 and flight_sec < 0.65:
        return ("smash", None)
    if arc_ratio < 0.12 and dist > 4.0 and speed >= 140.0:
        return ("drive", None)
    if end_depth > 4.0 and (arc_ratio >= 0.16 or flight_sec >= 0.75):
        return ("clear", None)
    return ("drive", None)


def _estimate_launch_speed_kmh(
    court_distance_m: float,
    flight_duration_sec: float,
    drag_length_m: float = DRAG_LENGTH_M,
) -> tuple[float | None, float | None, float]:
    if flight_duration_sec < 0.08 or court_distance_m < 0.8:
        return (None, None, 0.0)
    clamped = min(2.3, max(0.05, court_distance_m / drag_length_m))
    v0_mps = (drag_length_m * (math.exp(clamped) - 1.0)) / flight_duration_sec
    v0_kmh = max(25.0, min(420.0, v0_mps * 3.6))
    avg_kmh = max(15.0, min(320.0, (court_distance_m / flight_duration_sec) * 3.6))
    conf = min(0.95, max(0.35, 1.0 - abs(flight_duration_sec - 0.55) * 0.25))
    return (round(v0_kmh, 1), round(avg_kmh, 1), round(conf, 3))


def _joint_angle_deg(
    a: tuple[float, float, float],
    b: tuple[float, float, float],
    c: tuple[float, float, float],
) -> float | None:
    if a[2] < 0.2 or b[2] < 0.2 or c[2] < 0.2:
        return None
    v1 = (a[0] - b[0], a[1] - b[1])
    v2 = (c[0] - b[0], c[1] - b[1])
    return _angle_between_deg(v1, v2)


def _analyze_biomechanics(
    hits: list[HitEventV2],
    shots_by_id: dict[str, ShotSegmentV2],
    frames_by_idx: dict[int, FrameV2],
    fps: float,
) -> BiomechanicsBundleV2:
    safe_fps = fps if fps > 0 else 30.0
    samples: list[BiomechanicsSampleV2] = []
    grouped: dict[str, list[BiomechanicsSampleV2]] = defaultdict(list)

    for hit in hits:
        shot = shots_by_id.get(hit.shot_id)
        shot_type: ShotType = shot.shot_type if shot else "unknown"

        window_entities: list[tuple[int, EntityV2]] = []
        for fi in range(hit.frame_index - 6, hit.frame_index + 5):
            fr = frames_by_idx.get(fi)
            if fr is None:
                continue
            for ent in fr.entities:
                if ent.entity_id == hit.hitter_entity_id:
                    window_entities.append((fi, ent))
                    break

        pivot: tuple[int, EntityV2] | None = None
        if window_entities:
            pivot = min(window_entities, key=lambda x: abs(x[0] - hit.frame_index))

        used_full = bool(
            pivot is not None
            and pivot[1].keypoints is not None
            and len(pivot[1].keypoints) >= 17
        )

        dominant: str = "unknown"
        elbow_deg: float | None = None
        height_ratio: float | None = None
        snap_vel: float | None = None
        torso_deg: float | None = None
        prep_ready = True

        if used_full and pivot is not None:
            kps = pivot[1].keypoints or []
            lw, rw = kps[9], kps[10]
            ld = _dist2d((lw[0], lw[1]), hit.ball_image) if lw[2] >= 0.2 else 1e9
            rd = _dist2d((rw[0], rw[1]), hit.ball_image) if rw[2] >= 0.2 else 1e9
            is_right = rd <= ld
            dominant = "right" if is_right else "left"
            sh_i, el_i, wr_i = (6, 8, 10) if is_right else (5, 7, 9)

            best_elbow: float | None = None
            for fi, ent in window_entities:
                if abs(fi - hit.frame_index) > 1 or not ent.keypoints or len(ent.keypoints) < 17:
                    continue
                ang = _joint_angle_deg(ent.keypoints[sh_i], ent.keypoints[el_i], ent.keypoints[wr_i])
                if ang is not None and (best_elbow is None or ang > best_elbow):
                    best_elbow = ang
            elbow_deg = round(best_elbow, 1) if best_elbow is not None else None

            # Contact height ratio: (ankle_y - wrist_y) / body_height
            ankles = [kps[15][1] for _ in [0] if kps[15][2] >= 0.2] + [
                kps[16][1] for _ in [0] if kps[16][2] >= 0.2
            ]
            heads = [kps[0][1]] if kps[0][2] >= 0.2 else []
            if ankles and heads and kps[wr_i][2] >= 0.2:
                ankle_y = sum(ankles) / len(ankles)
                body_h = max(20.0, ankle_y - heads[0])
                height_ratio = round((ankle_y - kps[wr_i][1]) / body_h, 3)

            # Forearm snap angular velocity peak (deg/s)
            forearm_series: list[tuple[int, float]] = []
            min_sh_w, max_sh_w = 1e9, 0.0
            prep_checked = False
            prep_hit = False
            for fi, ent in window_entities:
                ek = ent.keypoints
                if not ek or len(ek) < 17:
                    continue
                if ek[5][2] >= 0.2 and ek[6][2] >= 0.2:
                    sw = abs(ek[5][0] - ek[6][0])
                    if sw > 4.0:
                        min_sh_w = min(min_sh_w, sw)
                        max_sh_w = max(max_sh_w, sw)
                if hit.frame_index - 5 <= fi <= hit.frame_index:
                    if ek[sh_i][2] >= 0.2 and ek[wr_i][2] >= 0.2:
                        prep_checked = True
                        if ek[wr_i][1] <= ek[sh_i][1] + 14.0:
                            prep_hit = True
                if hit.frame_index - 4 <= fi <= hit.frame_index + 1:
                    if ek[el_i][2] >= 0.2 and ek[wr_i][2] >= 0.2:
                        forearm_series.append(
                            (fi, math.atan2(ek[wr_i][1] - ek[el_i][1], ek[wr_i][0] - ek[el_i][0]))
                        )
            if prep_checked:
                prep_ready = prep_hit
            for i in range(1, len(forearm_series)):
                df = forearm_series[i][0] - forearm_series[i - 1][0]
                if df <= 0:
                    continue
                dtheta = abs(forearm_series[i][1] - forearm_series[i - 1][1])
                if dtheta > math.pi:
                    dtheta = 2.0 * math.pi - dtheta
                vel = math.degrees(dtheta) / (df / safe_fps)
                if math.isfinite(vel) and (snap_vel is None or vel > snap_vel):
                    snap_vel = round(vel, 1)
            if max_sh_w > 8.0 and min_sh_w < 1e8:
                cos_phi = max(0.25, min(0.995, min_sh_w / max_sh_w))
                torso_deg = round(max(5.0, min(70.0, math.degrees(math.acos(cos_phi)))), 1)

        score = 72.0
        tips: list[str] = []
        if elbow_deg is not None:
            if elbow_deg >= 150.0:
                score += 10.0
            else:
                score -= 8.0
                tips.append("tip_extend_elbow_higher")
        if height_ratio is not None:
            if height_ratio >= 1.10:
                score += 8.0
            elif height_ratio < 0.85:
                score -= 6.0
                tips.append("tip_raise_contact_point")
        if snap_vel is not None and snap_vel >= 600.0:
            score += 6.0
        if not prep_ready:
            score -= 8.0
            tips.append("tip_earlier_racket_preparation")
        if not tips:
            tips.append("tip_solid_stroke_mechanics")
        score = round(max(0.0, min(100.0, score)), 1)

        sample = BiomechanicsSampleV2(
            shot_id=hit.shot_id,
            frame_index=hit.frame_index,
            host_ts_us=hit.host_ts_us,
            entity_id=hit.hitter_entity_id,
            court_side=hit.hitter_side,
            shot_type=shot_type,
            dominant_hand=dominant,  # type: ignore[arg-type]
            elbow_extension_deg=elbow_deg,
            contact_height_ratio=height_ratio,
            forearm_snap_vel_deg_s=snap_vel,
            torso_rotation_deg=torso_deg,
            preparation_ready=prep_ready,
            overall_score=score,
            tips=tips,
            used_full_keypoints=used_full,
        )
        samples.append(sample)
        grouped[hit.hitter_entity_id].append(sample)

    by_entity: dict[str, BiomechanicsEntitySummaryV2] = {}
    for eid, grp in grouped.items():
        elbows = [s.elbow_extension_deg for s in grp if s.elbow_extension_deg is not None]
        heights = [s.contact_height_ratio for s in grp if s.contact_height_ratio is not None]
        snaps = [s.forearm_snap_vel_deg_s for s in grp if s.forearm_snap_vel_deg_s is not None]
        tip_counts = Counter(t for s in grp for t in s.tips)
        by_entity[eid] = BiomechanicsEntitySummaryV2(
            sample_count=len(grp),
            avg_overall_score=round(sum(s.overall_score for s in grp) / len(grp), 1),
            avg_elbow_extension_deg=round(sum(elbows) / len(elbows), 1) if elbows else None,
            avg_contact_height_ratio=round(sum(heights) / len(heights), 3) if heights else None,
            avg_forearm_snap_vel_deg_s=round(sum(snaps) / len(snaps), 1) if snaps else None,
            preparation_ready_ratio=round(
                sum(1 for s in grp if s.preparation_ready) / len(grp), 3
            ),
            top_tips=[t for t, _ in tip_counts.most_common(3)],
        )

    return BiomechanicsBundleV2(samples=samples, by_entity=by_entity)


def compute_session_analytics(
    session_id: str,
    match_format: MatchFormat,
    frames: list[FrameV2],
    fps: float,
    mapper: rallypaw_core.CourtMapper | None = None,
    camera_3d: rallypaw_core.MonocularCourtCamera | None = None,
    court_pixel_height: float = 360.0,
) -> AnalyticsV2:
    """Authoritative Step 2 analytics entrypoint delegating directly to Rust `rallypaw_core`."""
    if not frames:
        return AnalyticsV2(session_id=session_id, match_format=match_format)
    frames_json = "[" + ",".join(f.model_dump_json() for f in frames) + "]"
    analytics_json, rally_ids = rallypaw_core.compute_session_analytics_json(
        session_id,
        match_format,
        frames_json,
        float(fps),
        mapper,
        camera_3d,
        float(court_pixel_height),
    )
    for f, rid in zip(frames, rally_ids):
        f.rally_id = rid
    return AnalyticsV2.model_validate_json(analytics_json)


def compute_session_analytics_python(
    session_id: str,
    match_format: MatchFormat,
    frames: list[FrameV2],
    fps: float,
    mapper: rallypaw_core.CourtMapper | None = None,
    camera_3d: rallypaw_core.MonocularCourtCamera | None = None,
    court_pixel_height: float = 360.0,
) -> AnalyticsV2:
    """Reference pure-Python implementation retained for Rust vs Python parity & benchmark tests."""
    if not frames:
        return AnalyticsV2(session_id=session_id, match_format=match_format)

    safe_fps = fps if fps > 0 else 30.0
    frames_by_idx = {f.frame_index: f for f in frames}

    # 1. Extract ball observations
    ball_frames: list[tuple[FrameV2, tuple[float, float], tuple[float, float]]] = []
    for f in frames:
        if f.shuttlecocks:
            b = f.shuttlecocks[0]
            c2d = b.court_2d
            if c2d is None and mapper is not None:
                c2d = mapper.image_to_court(b.image[0], b.image[1], True)
            if c2d is not None:
                ball_frames.append((f, b.image, c2d))

    # 2. Segment rallies based on shuttlecock visibility gaps (> 1.5s gap splits rally)
    rallies_raw: list[list[tuple[FrameV2, tuple[float, float], tuple[float, float]]]] = []
    max_gap_us = 1_500_000
    for item in ball_frames:
        if not rallies_raw:
            rallies_raw.append([item])
        elif item[0].host_ts_us - rallies_raw[-1][-1][0].host_ts_us > max_gap_us:
            rallies_raw.append([item])
        else:
            rallies_raw[-1].append(item)

    hits: list[HitEventV2] = []
    shots: list[ShotSegmentV2] = []
    rallies: list[RallySummaryV2] = []
    all_landings: list[LandingPointV2] = []
    upper_landings: list[LandingPointV2] = []
    lower_landings: list[LandingPointV2] = []

    min_hit_gap_us = 250_000

    for r_idx, r_obs in enumerate(rallies_raw, start=1):
        if len(r_obs) < 3:
            continue

        # Assign rally_id onto frames in span
        r_start_f = r_obs[0][0].frame_index
        r_end_f = r_obs[-1][0].frame_index
        for f in frames:
            if r_start_f <= f.frame_index <= r_end_f:
                f.rally_id = r_idx

        # Detect hit indices inside this rally: first observation + velocity direction inflections
        hit_indices: list[int] = [0]
        last_hit_ts = r_obs[0][0].host_ts_us
        for i in range(1, len(r_obs) - 1):
            f_prev, img_prev, _ = r_obs[i - 1]
            f_cur, img_cur, _ = r_obs[i]
            f_next, img_next, _ = r_obs[i + 1]
            if f_cur.host_ts_us - last_hit_ts < min_hit_gap_us:
                continue
            v_in = (img_cur[0] - img_prev[0], img_cur[1] - img_prev[1])
            v_out = (img_next[0] - img_cur[0], img_next[1] - img_cur[1])
            dt_out = max((f_next.host_ts_us - f_cur.host_ts_us) / 1_000_000.0, 1.0 / safe_fps)
            out_speed_px = math.hypot(v_out[0], v_out[1]) / dt_out
            turn_deg = _angle_between_deg(v_in, v_out)
            if turn_deg >= 50.0 and out_speed_px >= 90.0:
                hit_indices.append(i)
                last_hit_ts = f_cur.host_ts_us

        # Build HitEventV2 and ShotSegmentV2 records with causal shot_id
        rally_hits: list[HitEventV2] = []
        for h_ord, obs_i in enumerate(hit_indices, start=1):
            f_cur, img_cur, court_cur = r_obs[obs_i]
            shot_id = f"shot_r{r_idx}_{h_ord:03d}"

            # Pick nearest player entity as hitter (supports singles & doubles seamlessly)
            player_positions = {
                e.entity_id: e.foot_court
                for e in f_cur.entities
                if e.foot_court is not None
            }
            hitter_entity_id = "player_u1" if court_cur[1] < NET_Y_M else "player_l1"
            hitter_side: CourtSide = "upper" if court_cur[1] < NET_Y_M else "lower"
            hit_court_corrected = court_cur

            def _img_anchor(e: EntityV2) -> tuple[float, float] | None:
                if e.keypoints and len(e.keypoints) >= 11:
                    rw, lw = e.keypoints[10], e.keypoints[9]
                    dr = _dist2d((rw[0], rw[1]), img_cur) if rw[2] >= 0.2 else 1e9
                    dl = _dist2d((lw[0], lw[1]), img_cur) if lw[2] >= 0.2 else 1e9
                    if dr <= dl and dr < 1e8:
                        return (rw[0], rw[1])
                    if dl < 1e8:
                        return (lw[0], lw[1])
                if e.bbox is not None:
                    return (0.5 * (e.bbox[0] + e.bbox[2]), 0.3 * e.bbox[1] + 0.7 * e.bbox[3])
                return e.foot_image

            if f_cur.entities:
                closest = min(
                    f_cur.entities,
                    key=lambda e: _dist2d(a, img_cur) if (a := _img_anchor(e)) is not None else 1e9,
                )
                hitter_entity_id = closest.entity_id
                hitter_side = closest.court_side if closest.court_side != "unknown" else hitter_side
                if closest.foot_court is not None:
                    hit_court_corrected = closest.foot_court

            turn_deg = 0.0
            out_speed_px = 0.0
            if 0 < obs_i < len(r_obs) - 1:
                v_in = (img_cur[0] - r_obs[obs_i - 1][1][0], img_cur[1] - r_obs[obs_i - 1][1][1])
                v_out = (r_obs[obs_i + 1][1][0] - img_cur[0], r_obs[obs_i + 1][1][1] - img_cur[1])
                dt_out = max(
                    (r_obs[obs_i + 1][0].host_ts_us - f_cur.host_ts_us) / 1_000_000.0,
                    1.0 / safe_fps,
                )
                turn_deg = round(_angle_between_deg(v_in, v_out), 1)
                out_speed_px = round(math.hypot(v_out[0], v_out[1]) / dt_out, 1)

            hit_ev = HitEventV2(
                shot_id=shot_id,
                rally_id=r_idx,
                frame_index=f_cur.frame_index,
                host_ts_us=f_cur.host_ts_us,
                camera_id=f_cur.camera_id,
                hitter_entity_id=hitter_entity_id,
                hitter_side=hitter_side,
                ball_image=img_cur,
                hit_court=hit_court_corrected,
                player_positions=player_positions,
                outbound_speed_px_s=out_speed_px,
                direction_change_deg=turn_deg,
                confidence=0.88 if turn_deg >= 50.0 else 0.72,
            )
            rally_hits.append(hit_ev)
            hits.append(hit_ev)

        # Build shot trajectory segments between consecutive hits (and terminal landing)
        for idx_h, hit_ev in enumerate(rally_hits):
            start_i = hit_indices[idx_h]
            is_terminal = idx_h == len(rally_hits) - 1
            end_i = (len(r_obs) - 1) if is_terminal else hit_indices[idx_h + 1]
            if end_i <= start_i:
                continue
            seg_obs = r_obs[start_i : end_i + 1]
            f_start = seg_obs[0][0]
            f_end, end_img, end_raw_court = seg_obs[-1]
            start_court = hit_ev.hit_court
            end_court = rally_hits[idx_h + 1].hit_court if not is_terminal else end_raw_court

            flight_sec = max((f_end.host_ts_us - f_start.host_ts_us) / 1_000_000.0, 0.0)
            court_dist = _dist2d(start_court, end_court)
            avg_mps = court_dist / flight_sec if flight_sec > 1e-3 else 0.0
            is_cross = abs(end_court[0] - start_court[0]) >= 2.2

            # Image-space arc ratio
            ys = [o[1][1] for o in seg_obs]
            chord_y = 0.5 * (ys[0] + ys[-1])
            peak_lift_px = max(0.0, chord_y - min(ys))
            span_px = max(20.0, _dist2d(seg_obs[0][1], seg_obs[-1][1]))
            arc_ratio = round(peak_lift_px / span_px, 3)

            launch_kmh, avg_kmh, speed_conf = _estimate_launch_speed_kmh(court_dist, flight_sec)
            shot_type, serve_zone = _classify_shot(
                start_court=start_court,
                end_court=end_court,
                flight_sec=flight_sec,
                arc_ratio=arc_ratio,
                is_first_in_rally=(idx_h == 0),
                launch_speed_kmh=launch_kmh,
            )

            # MonoTrack 3D physics solve via Rust rallypaw_core
            traj_3d: Trajectory3DProfileV2 | None = None
            if camera_3d is not None and len(seg_obs) >= 4:
                obs_tuples = [
                    ((o[0].host_ts_us - f_start.host_ts_us) / 1_000_000.0, o[1][0], o[1][1])
                    for o in seg_obs
                ]
                raw_3d = rallypaw_core.solve_shot_3d(
                    camera_3d,
                    obs_tuples,
                    start_court,
                    end_court,
                    shot_type,
                    is_terminal,
                    court_pixel_height,
                )
                if raw_3d is not None:
                    traj_3d = Trajectory3DProfileV2(
                        points_3d=[Point3DSampleV2(**p) for p in raw_3d["points_3d"]],
                        launch_speed_3d_kmh=round(float(raw_3d["launch_speed_3d_kmh"]), 1),
                        launch_elevation_deg=round(float(raw_3d["launch_elevation_deg"]), 1),
                        apex_height_m=round(float(raw_3d["apex_height_m"]), 2),
                        net_clearance_m=(
                            round(float(raw_3d["net_clearance_m"]), 2)
                            if raw_3d["net_clearance_m"] is not None
                            else None
                        ),
                        reprojection_error_px=round(float(raw_3d["reprojection_error_px"]), 2),
                        estimated_drag_length_m=round(float(raw_3d["estimated_drag_length_m"]), 2),
                    )
                    # Fuse 3D launch speed if reprojection error is tight
                    if traj_3d.reprojection_error_px < 18.0:
                        launch_kmh = round(
                            0.5 * traj_3d.launch_speed_3d_kmh + 0.5 * (launch_kmh or traj_3d.launch_speed_3d_kmh),
                            1,
                        )

            target_half: CourtSide = "upper" if end_court[1] < NET_Y_M else "lower"
            landing = LandingPointV2(
                court=end_court,
                image=end_img,
                target_half=target_half,
                in_singles=_in_singles_court(end_court),
                in_doubles=_in_doubles_court(end_court),
                is_terminal=is_terminal,
            )
            all_landings.append(landing)
            if target_half == "upper":
                upper_landings.append(landing)
            else:
                lower_landings.append(landing)

            shots.append(
                ShotSegmentV2(
                    shot_id=hit_ev.shot_id,
                    rally_id=r_idx,
                    start_frame=f_start.frame_index,
                    end_frame=f_end.frame_index,
                    start_host_ts_us=f_start.host_ts_us,
                    end_host_ts_us=f_end.host_ts_us,
                    hitter_entity_id=hit_ev.hitter_entity_id,
                    hitter_side=hit_ev.hitter_side,
                    shot_type=shot_type,
                    serve_zone=serve_zone,
                    is_cross_court=is_cross,
                    is_terminal=is_terminal,
                    flight_duration_sec=round(flight_sec, 3),
                    court_distance_m=round(court_dist, 2),
                    avg_court_speed_mps=round(avg_mps, 2),
                    arc_ratio=arc_ratio,
                    shot_confidence=0.82,
                    estimated_launch_speed_kmh=launch_kmh,
                    avg_flight_speed_kmh=avg_kmh,
                    speed_confidence=speed_conf,
                    court_points=[o[2] for o in seg_obs],
                    landing_point=landing,
                    trajectory_3d=traj_3d,
                )
            )

        # Compute per-entity movement stats inside the rally
        ent_dists: dict[str, float] = defaultdict(float)
        ent_speeds: dict[str, list[float]] = defaultdict(list)
        ent_prev_pos: dict[str, tuple[float, float]] = {}
        for f in frames:
            if not (r_start_f <= f.frame_index <= r_end_f):
                continue
            for e in f.entities:
                if e.foot_court is not None:
                    if e.entity_id in ent_prev_pos:
                        step = _dist2d(ent_prev_pos[e.entity_id], e.foot_court)
                        if 0.05 <= step <= 2.5:
                            ent_dists[e.entity_id] += step
                    ent_prev_pos[e.entity_id] = e.foot_court
                if e.speed_mps is not None:
                    ent_speeds[e.entity_id].append(e.speed_mps)

        ent_stats: dict[str, EntityRallyStatsV2] = {}
        for eid in set(ent_dists.keys()) | set(ent_speeds.keys()):
            spds = ent_speeds.get(eid, [])
            ent_stats[eid] = EntityRallyStatsV2(
                distance_m=round(ent_dists.get(eid, 0.0), 2),
                avg_speed_mps=round(sum(spds) / len(spds), 2) if spds else 0.0,
                max_speed_mps=round(max(spds), 2) if spds else 0.0,
            )

        rallies.append(
            RallySummaryV2(
                rally_id=r_idx,
                start_frame=r_start_f,
                end_frame=r_end_f,
                start_host_ts_us=r_obs[0][0].host_ts_us,
                end_host_ts_us=r_obs[-1][0].host_ts_us,
                duration_sec=round(
                    max((r_obs[-1][0].host_ts_us - r_obs[0][0].host_ts_us) / 1_000_000.0, 0.0),
                    3,
                ),
                hit_count=len(rally_hits),
                entity_stats=ent_stats,
            )
        )

    # 3. Landing zones & entity tactics
    landing_bundle = LandingZonesBundleV2(
        overall=_build_landing_grid(all_landings),
        upper_half=_build_landing_grid(upper_landings),
        lower_half=_build_landing_grid(lower_landings),
    )

    shots_by_entity: dict[str, list[ShotSegmentV2]] = defaultdict(list)
    side_by_entity: dict[str, CourtSide] = {}
    for s in shots:
        shots_by_entity[s.hitter_entity_id].append(s)
        side_by_entity[s.hitter_entity_id] = s.hitter_side

    entity_tactics: dict[str, EntityTacticsV2] = {}
    for eid, eshots in shots_by_entity.items():
        type_counts = Counter(s.shot_type for s in eshots)
        speeds = [s.estimated_launch_speed_kmh for s in eshots if s.estimated_launch_speed_kmh is not None]
        clearances = [
            s.trajectory_3d.net_clearance_m
            for s in eshots
            if s.trajectory_3d is not None and s.trajectory_3d.net_clearance_m is not None
        ]
        total_dist = sum(r.entity_stats[eid].distance_m for r in rallies if eid in r.entity_stats)
        avg_move = round(total_dist / max(len(eshots), 1), 2)
        entity_tactics[eid] = EntityTacticsV2(
            court_side=side_by_entity[eid],
            avg_move_distance_m=avg_move,
            efficiency_score=round(max(40.0, min(98.0, 90.0 - avg_move * 4.0)), 1),
            step_directness=0.85,
            arrival_quality=0.82,
            shot_type_counts=dict(type_counts),
            avg_launch_speed_kmh=round(sum(speeds) / len(speeds), 1) if speeds else None,
            avg_net_clearance_m=round(sum(clearances) / len(clearances), 2) if clearances else None,
        )

    # 4. Biomechanics using full 17-keypoint frame stream
    shots_by_id = {s.shot_id: s for s in shots}
    biomechanics = _analyze_biomechanics(hits, shots_by_id, frames_by_idx, safe_fps)

    # 5. Summary
    all_speeds = [s.estimated_launch_speed_kmh for s in shots if s.estimated_launch_speed_kmh is not None]
    all_clearances = [
        s.trajectory_3d.net_clearance_m
        for s in shots
        if s.trajectory_3d is not None and s.trajectory_3d.net_clearance_m is not None
    ]
    summary = AnalyticsSummaryV2(
        total_rallies=len(rallies),
        total_hits=len(hits),
        total_shots=len(shots),
        overall_spread_entropy=landing_bundle.overall.spread_entropy,
        avg_launch_speed_kmh=round(sum(all_speeds) / len(all_speeds), 1) if all_speeds else None,
        max_launch_speed_kmh=round(max(all_speeds), 1) if all_speeds else None,
        avg_net_clearance_m=round(sum(all_clearances) / len(all_clearances), 2) if all_clearances else None,
    )

    return AnalyticsV2(
        session_id=session_id,
        match_format=match_format,
        summary=summary,
        rallies=rallies,
        hits=hits,
        shots=shots,
        landing_zones=landing_bundle,
        entity_tactics=entity_tactics,
        biomechanics=biomechanics,
    )
