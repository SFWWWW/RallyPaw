use pyo3::exceptions::PyValueError;
use pyo3::prelude::*;
use pyo3::types::{PyDict, PyList};
use ::rallypaw_core::{
    compute_expanded_roi, compute_four_timestamp_sync, compute_session_analytics,
    detect_sync_led_pulses, fit_sync_alignment, validate_assets_json, validate_frame_json,
    validate_manifest_json, BallDetectionInput, CourtConstants, CourtCorners, CourtMapper, FrameV2,
    MonoTrack3DSolver, MonocularCourtCamera, MultiEntityPlayerTracker, Observation2D, Point2D,
    PoseDetectionInput, ShotType, ShuttlecockTracker, SyncAlignmentModel,
};

fn parse_shot_type(s: &str) -> ShotType {
    match s {
        "serve_short" => ShotType::ServeShort,
        "serve_deep" => ShotType::ServeDeep,
        "clear" => ShotType::Clear,
        "drop" => ShotType::Drop,
        "smash" => ShotType::Smash,
        "drive" => ShotType::Drive,
        "lift" => ShotType::Lift,
        "net_shot" => ShotType::NetShot,
        _ => ShotType::Unknown,
    }
}

#[pyclass(name = "CourtMapper")]
#[derive(Clone)]
struct PyCourtMapper {
    inner: CourtMapper,
}

#[pymethods]
impl PyCourtMapper {
    #[new]
    #[pyo3(signature = (corners, court_width=CourtConstants::COURT_WIDTH, court_length=CourtConstants::COURT_LENGTH))]
    fn new(corners: Vec<(f64, f64)>, court_width: f64, court_length: f64) -> PyResult<Self> {
        if corners.len() != 4 {
            return Err(PyValueError::new_err("corners must contain exactly 4 (x, y) pairs"));
        }
        let cc = CourtCorners::from_array([
            Point2D::new(corners[0].0, corners[0].1),
            Point2D::new(corners[1].0, corners[1].1),
            Point2D::new(corners[2].0, corners[2].1),
            Point2D::new(corners[3].0, corners[3].1),
        ]);
        let inner = CourtMapper::new(cc, court_width, court_length)
            .map_err(|e| PyValueError::new_err(e.to_string()))?;
        Ok(Self { inner })
    }

    #[pyo3(signature = (x, y, round_to_2_decimals=true))]
    fn image_to_court(&self, x: f64, y: f64, round_to_2_decimals: bool) -> (f64, f64) {
        let p = self.inner.image_to_court(Point2D::new(x, y), round_to_2_decimals);
        (p.x, p.y)
    }

    #[pyo3(signature = (x, y, round_to_2_decimals=true))]
    fn court_to_image(&self, x: f64, y: f64, round_to_2_decimals: bool) -> (f64, f64) {
        let p = self.inner.court_to_image(Point2D::new(x, y), round_to_2_decimals);
        (p.x, p.y)
    }

    #[pyo3(signature = (x, y, margin=CourtConstants::PLAYER_COURT_FILTER_MARGIN))]
    fn is_image_point_on_court(&self, x: f64, y: f64, margin: f64) -> bool {
        self.inner.is_image_point_on_court(Point2D::new(x, y), margin)
    }

    #[getter]
    fn mid_height(&self) -> i32 {
        self.inner.mid_height
    }

    #[getter]
    fn image_to_court_matrix(&self) -> Vec<f64> {
        self.inner.image_to_court_matrix.m.to_vec()
    }

    #[getter]
    fn court_to_image_matrix(&self) -> Vec<f64> {
        self.inner.court_to_image_matrix.m.to_vec()
    }

    fn overlay_lines<'py>(&self, py: Python<'py>) -> PyResult<Bound<'py, PyList>> {
        let list = PyList::empty(py);
        for line in &self.inner.overlay_lines {
            let d = PyDict::new(py);
            d.set_item("start", (line.start.x, line.start.y))?;
            d.set_item("end", (line.end.x, line.end.y))?;
            d.set_item("weight", line.weight)?;
            d.set_item("is_net", line.is_net)?;
            list.append(d)?;
        }
        Ok(list)
    }

    fn expanded_roi(&self, image_width: i32, image_height: i32) -> Vec<(f64, f64)> {
        let rect = compute_expanded_roi(self.inner.image_corners, image_width, image_height);
        rect.corner_pairs().iter().map(|p| (p[0], p[1])).collect()
    }
}

#[pyclass(name = "MonocularCourtCamera")]
#[derive(Clone)]
struct PyMonocularCourtCamera {
    inner: MonocularCourtCamera,
}

#[pymethods]
impl PyMonocularCourtCamera {
    #[staticmethod]
    fn from_court_mapper(mapper: &PyCourtMapper, image_width: f64, image_height: f64) -> Self {
        Self {
            inner: MonocularCourtCamera::from_court_mapper(&mapper.inner, image_width, image_height),
        }
    }

    fn project(&self, x: f64, y: f64, z: f64) -> Option<(f64, f64)> {
        self.inner.project(x, y, z).map(|p| (p.x, p.y))
    }

    #[getter]
    fn focal_length_px(&self) -> f64 {
        self.inner.focal_length_px
    }

    #[getter]
    fn proj_matrix(&self) -> Vec<f64> {
        self.inner.proj_matrix.to_vec()
    }
}

#[pyclass(name = "SyncAlignmentModel")]
#[derive(Clone)]
struct PySyncAlignmentModel {
    inner: SyncAlignmentModel,
}

#[pymethods]
impl PySyncAlignmentModel {
    #[new]
    #[pyo3(signature = (scale=1.0, offset_us=0.0, residual_ms=0.0, matched_events=0))]
    fn new(scale: f64, offset_us: f64, residual_ms: f64, matched_events: usize) -> Self {
        Self {
            inner: SyncAlignmentModel {
                scale,
                offset_us,
                residual_ms,
                matched_events,
            },
        }
    }

    #[getter]
    fn scale(&self) -> f64 {
        self.inner.scale
    }

    #[getter]
    fn offset_us(&self) -> f64 {
        self.inner.offset_us
    }

    #[getter]
    fn residual_ms(&self) -> f64 {
        self.inner.residual_ms
    }

    #[getter]
    fn matched_events(&self) -> usize {
        self.inner.matched_events
    }

    fn map_to_master_us(&self, source_ts_us: i64) -> i64 {
        self.inner.map_to_master_us(source_ts_us)
    }
}

#[pyfunction]
#[pyo3(signature = (x0, y0, z0, vx0, vy0, vz0, drag_length_m, sample_times_sec))]
#[allow(clippy::too_many_arguments)]
fn integrate_rk4(
    x0: f64,
    y0: f64,
    z0: f64,
    vx0: f64,
    vy0: f64,
    vz0: f64,
    drag_length_m: f64,
    sample_times_sec: Vec<f64>,
) -> Vec<(f64, f64, f64, f64)> {
    MonoTrack3DSolver::integrate_rk4(x0, y0, z0, vx0, vy0, vz0, drag_length_m, &sample_times_sec)
        .into_iter()
        .map(|p| (p.x, p.y, p.z, p.time_sec))
        .collect()
}

#[pyfunction]
#[pyo3(signature = (camera, observations, start_court, end_court, shot_type="unknown", is_terminal=false, court_pixel_height=330.0))]
#[allow(clippy::too_many_arguments)]
fn solve_shot_3d<'py>(
    py: Python<'py>,
    camera: &PyMonocularCourtCamera,
    observations: Vec<(f64, f64, f64)>,
    start_court: (f64, f64),
    end_court: (f64, f64),
    shot_type: &str,
    is_terminal: bool,
    court_pixel_height: f64,
) -> PyResult<Option<Bound<'py, PyDict>>> {
    let obs: Vec<Observation2D> = observations
        .into_iter()
        .map(|(t, u, v)| Observation2D {
            time_sec: t,
            image: Point2D::new(u, v),
        })
        .collect();
    let profile = MonoTrack3DSolver::solve_shot(
        &camera.inner,
        &obs,
        Point2D::new(start_court.0, start_court.1),
        Point2D::new(end_court.0, end_court.1),
        parse_shot_type(shot_type),
        is_terminal,
        court_pixel_height,
    );
    match profile {
        None => Ok(None),
        Some(p) => {
            let d = PyDict::new(py);
            let pts = PyList::empty(py);
            for pt in p.points_3d {
                let pd = PyDict::new(py);
                pd.set_item("x", pt.x)?;
                pd.set_item("y", pt.y)?;
                pd.set_item("z", pt.z)?;
                pd.set_item("time_sec", pt.time_sec)?;
                pts.append(pd)?;
            }
            d.set_item("points_3d", pts)?;
            d.set_item("launch_speed_3d_kmh", p.launch_speed_3d_kmh)?;
            d.set_item("launch_elevation_deg", p.launch_elevation_deg)?;
            d.set_item("apex_height_m", p.apex_height_m)?;
            d.set_item("net_clearance_m", p.net_clearance_m)?;
            d.set_item("reprojection_error_px", p.reprojection_error_px)?;
            d.set_item("estimated_drag_length_m", p.estimated_drag_length_m)?;
            Ok(Some(d))
        }
    }
}

#[pyfunction]
fn py_compute_four_timestamp_sync(
    t1_device_us: i64,
    t2_host_rx_us: i64,
    t3_host_tx_us: i64,
    t4_device_rx_us: i64,
) -> (f64, f64) {
    let r = compute_four_timestamp_sync(t1_device_us, t2_host_rx_us, t3_host_tx_us, t4_device_rx_us);
    (r.offset_us, r.rtt_us)
}

#[pyfunction]
#[pyo3(signature = (luminance_series, fps, z_threshold=4.0, min_separation_s=1.0))]
fn py_detect_sync_led_pulses(
    luminance_series: Vec<f64>,
    fps: f64,
    z_threshold: f64,
    min_separation_s: f64,
) -> Vec<i64> {
    detect_sync_led_pulses(&luminance_series, fps, z_threshold, min_separation_s)
}

#[pyfunction]
fn py_fit_sync_alignment(
    source_pulses_us: Vec<i64>,
    master_pulses_us: Vec<i64>,
) -> PyResult<PySyncAlignmentModel> {
    let model = fit_sync_alignment(&source_pulses_us, &master_pulses_us)
        .map_err(|e| PyValueError::new_err(e.to_string()))?;
    Ok(PySyncAlignmentModel { inner: model })
}

#[pyfunction]
fn py_validate_manifest_json(raw: &str) -> PyResult<String> {
    let m = validate_manifest_json(raw).map_err(|e| PyValueError::new_err(e.to_string()))?;
    serde_json::to_string(&m).map_err(|e| PyValueError::new_err(e.to_string()))
}

#[pyfunction]
fn py_validate_frame_json(raw: &str) -> PyResult<String> {
    let f = validate_frame_json(raw).map_err(|e| PyValueError::new_err(e.to_string()))?;
    serde_json::to_string(&f).map_err(|e| PyValueError::new_err(e.to_string()))
}

#[pyfunction]
fn py_validate_assets_json(raw: &str) -> PyResult<String> {
    let a = validate_assets_json(raw).map_err(|e| PyValueError::new_err(e.to_string()))?;
    serde_json::to_string(&a).map_err(|e| PyValueError::new_err(e.to_string()))
}

#[pyclass(name = "RustMultiEntityPlayerTracker")]
struct PyMultiEntityPlayerTracker {
    inner: MultiEntityPlayerTracker,
}

#[pymethods]
impl PyMultiEntityPlayerTracker {
    #[new]
    #[pyo3(signature = (mapper, match_format="singles", court_margin_m=0.85))]
    fn new(mapper: &PyCourtMapper, match_format: &str, court_margin_m: f64) -> Self {
        Self {
            inner: MultiEntityPlayerTracker::new(mapper.inner.clone(), match_format, court_margin_m),
        }
    }

    fn update_json(
        &mut self,
        poses_json: &str,
        frame_index: u64,
        host_ts_us: i64,
    ) -> PyResult<String> {
        let poses: Vec<PoseDetectionInput> = serde_json::from_str(poses_json)
            .map_err(|e| PyValueError::new_err(format!("invalid poses_json: {e}")))?;
        let entities = self.inner.update(&poses, frame_index, host_ts_us);
        serde_json::to_string(&entities)
            .map_err(|e| PyValueError::new_err(format!("serialize error: {e}")))
    }
}

#[pyclass(name = "RustShuttlecockTracker")]
struct PyShuttlecockTracker {
    inner: ShuttlecockTracker,
}

#[pymethods]
impl PyShuttlecockTracker {
    #[new]
    #[pyo3(signature = (mapper, max_jump_px=240.0, max_missing_frames=5))]
    fn new(mapper: &PyCourtMapper, max_jump_px: f64, max_missing_frames: usize) -> Self {
        Self {
            inner: ShuttlecockTracker::new(mapper.inner.clone(), max_jump_px, max_missing_frames),
        }
    }

    fn update_json(&mut self, balls_json: &str) -> PyResult<String> {
        let balls: Vec<BallDetectionInput> = serde_json::from_str(balls_json)
            .map_err(|e| PyValueError::new_err(format!("invalid balls_json: {e}")))?;
        let shuttles = self.inner.update(&balls);
        serde_json::to_string(&shuttles)
            .map_err(|e| PyValueError::new_err(format!("serialize error: {e}")))
    }
}

#[pyfunction]
#[pyo3(signature = (session_id, match_format, frames_json, fps, mapper=None, camera_3d=None, court_pixel_height=360.0))]
#[allow(clippy::too_many_arguments)]
fn compute_session_analytics_json(
    session_id: &str,
    match_format: &str,
    frames_json: &str,
    fps: f64,
    mapper: Option<&PyCourtMapper>,
    camera_3d: Option<&PyMonocularCourtCamera>,
    court_pixel_height: f64,
) -> PyResult<(String, Vec<Option<u64>>)> {
    let mut frames: Vec<FrameV2> = serde_json::from_str(frames_json)
        .map_err(|e| PyValueError::new_err(format!("invalid frames_json: {e}")))?;
    let analytics = compute_session_analytics(
        session_id,
        match_format,
        &mut frames,
        fps,
        mapper.map(|m| &m.inner),
        camera_3d.map(|c| &c.inner),
        court_pixel_height,
    );
    let rally_ids: Vec<Option<u64>> = frames.iter().map(|f| f.rally_id).collect();
    let analytics_json = serde_json::to_string(&analytics)
        .map_err(|e| PyValueError::new_err(format!("serialize analytics failed: {e}")))?;
    Ok((analytics_json, rally_ids))
}

#[pyfunction]
#[pyo3(signature = (session_id, match_format, frames_json, fps, mapper=None, camera_3d=None, court_pixel_height=360.0, iterations=10))]
#[allow(clippy::too_many_arguments)]
fn benchmark_analytics_native_us(
    session_id: &str,
    match_format: &str,
    frames_json: &str,
    fps: f64,
    mapper: Option<&PyCourtMapper>,
    camera_3d: Option<&PyMonocularCourtCamera>,
    court_pixel_height: f64,
    iterations: usize,
) -> PyResult<f64> {
    let base_frames: Vec<FrameV2> = serde_json::from_str(frames_json)
        .map_err(|e| PyValueError::new_err(format!("invalid frames_json: {e}")))?;
    let iters = iterations.max(1);
    let mut times_us = Vec::with_capacity(iters);
    for _ in 0..iters {
        let mut cloned = base_frames.clone();
        let t0 = std::time::Instant::now();
        let _ = compute_session_analytics(
            session_id,
            match_format,
            &mut cloned,
            fps,
            mapper.map(|m| &m.inner),
            camera_3d.map(|c| &c.inner),
            court_pixel_height,
        );
        times_us.push(t0.elapsed().as_secs_f64() * 1_000_000.0);
    }
    times_us.sort_by(|a, b| a.total_cmp(b));
    Ok(times_us[times_us.len() / 2])
}

#[pymodule]
fn rallypaw_core(m: &Bound<'_, PyModule>) -> PyResult<()> {
    m.add_class::<PyCourtMapper>()?;
    m.add_class::<PyMonocularCourtCamera>()?;
    m.add_class::<PySyncAlignmentModel>()?;
    m.add_class::<PyMultiEntityPlayerTracker>()?;
    m.add_class::<PyShuttlecockTracker>()?;
    m.add_function(wrap_pyfunction!(integrate_rk4, m)?)?;
    m.add_function(wrap_pyfunction!(solve_shot_3d, m)?)?;
    m.add_function(wrap_pyfunction!(compute_session_analytics_json, m)?)?;
    m.add_function(wrap_pyfunction!(benchmark_analytics_native_us, m)?)?;
    m.add_function(wrap_pyfunction!(py_compute_four_timestamp_sync, m)?)?;
    m.add_function(wrap_pyfunction!(py_detect_sync_led_pulses, m)?)?;
    m.add_function(wrap_pyfunction!(py_fit_sync_alignment, m)?)?;
    m.add_function(wrap_pyfunction!(py_validate_manifest_json, m)?)?;
    m.add_function(wrap_pyfunction!(py_validate_frame_json, m)?)?;
    m.add_function(wrap_pyfunction!(py_validate_assets_json, m)?)?;
    // Clean aliases without py_ prefix
    m.add("compute_four_timestamp_sync", m.getattr("py_compute_four_timestamp_sync")?)?;
    m.add("detect_sync_led_pulses", m.getattr("py_detect_sync_led_pulses")?)?;
    m.add("fit_sync_alignment", m.getattr("py_fit_sync_alignment")?)?;
    m.add("validate_manifest_json", m.getattr("py_validate_manifest_json")?)?;
    m.add("validate_frame_json", m.getattr("py_validate_frame_json")?)?;
    m.add("validate_assets_json", m.getattr("py_validate_assets_json")?)?;
    Ok(())
}
