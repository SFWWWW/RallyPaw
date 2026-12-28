//! Stable C-ABI FFI surface for future mobile native builds (Kotlin JNI / Swift / Dart FFI / C++).
//!
//! Uses UTF-8 JSON strings across the ABI boundary so mobile languages never duplicate
//! deterministic geometry, 3D RK4 physics, or tactical/biomechanics logic.

use std::ffi::{CStr, CString};
use std::os::raw::c_char;

use serde::Deserialize;

use crate::analytics::compute_session_analytics;
use crate::court::{CourtConstants, CourtCorners, CourtMapper, Point2D};
use crate::physics3d::MonocularCourtCamera;
use crate::protocol::FrameV2;

#[derive(Deserialize)]
struct AnalyzeSessionRequest {
    session_id: String,
    match_format: String,
    fps: f64,
    #[serde(default)]
    corners: Option<[[f64; 2]; 4]>,
    #[serde(default)]
    image_width: Option<f64>,
    #[serde(default)]
    image_height: Option<f64>,
    frames: Vec<FrameV2>,
}

fn to_c_string(s: String) -> *mut c_char {
    CString::new(s)
        .unwrap_or_else(|_| CString::new("{\"error\":\"interior nul byte\"}").unwrap())
        .into_raw()
}

/// Return the `rallypaw-core` semantic version string (caller frees via `rallypaw_free_string`).
#[no_mangle]
pub extern "C" fn rallypaw_core_version() -> *mut c_char {
    to_c_string(env!("CARGO_PKG_VERSION").to_string())
}

/// Free a string previously allocated by `rallypaw_*` C-ABI functions.
///
/// # Safety
/// `ptr` must be null or a pointer returned by a `rallypaw_*` FFI function.
#[no_mangle]
pub unsafe extern "C" fn rallypaw_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr));
    }
}

/// Run the full Step 2 deterministic analytics engine over a JSON request (Protocol v2.0).
///
/// # Safety
/// `request_json` must be a valid NUL-terminated UTF-8 C string.
#[no_mangle]
pub unsafe extern "C" fn rallypaw_analyze_session_json(
    request_json: *const c_char,
) -> *mut c_char {
    if request_json.is_null() {
        return to_c_string("{\"error\":\"null request_json\"}".to_string());
    }
    let raw = match CStr::from_ptr(request_json).to_str() {
        Ok(s) => s,
        Err(e) => return to_c_string(format!("{{\"error\":\"invalid utf8: {e}\"}}")),
    };
    let mut req: AnalyzeSessionRequest = match serde_json::from_str(raw) {
        Ok(r) => r,
        Err(e) => return to_c_string(format!("{{\"error\":\"json parse failed: {e}\"}}")),
    };

    let mapper = req.corners.and_then(|c| {
        let cc = CourtCorners::from_array([
            Point2D::new(c[0][0], c[0][1]),
            Point2D::new(c[1][0], c[1][1]),
            Point2D::new(c[2][0], c[2][1]),
            Point2D::new(c[3][0], c[3][1]),
        ]);
        CourtMapper::new(cc, CourtConstants::COURT_WIDTH, CourtConstants::COURT_LENGTH).ok()
    });
    let cam = mapper.as_ref().map(|m| {
        MonocularCourtCamera::from_court_mapper(
            m,
            req.image_width.unwrap_or(1280.0),
            req.image_height.unwrap_or(720.0),
        )
    });
    let court_px_h = req
        .corners
        .map(|c| (c[3][1] - c[0][1]).max(120.0))
        .unwrap_or(360.0);

    let analytics = compute_session_analytics(
        &req.session_id,
        &req.match_format,
        &mut req.frames,
        req.fps,
        mapper.as_ref(),
        cam.as_ref(),
        court_px_h,
    );
    match serde_json::to_string(&analytics) {
        Ok(out) => to_c_string(out),
        Err(e) => to_c_string(format!("{{\"error\":\"serialize failed: {e}\"}}")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn c_abi_version_and_empty_session_roundtrip() {
        unsafe {
            let v_ptr = rallypaw_core_version();
            let v_str = CStr::from_ptr(v_ptr).to_str().unwrap().to_string();
            rallypaw_free_string(v_ptr);
            assert_eq!(v_str, "1.1.0");

            let req = CString::new(
                r#"{"session_id":"s_ffi","match_format":"doubles","fps":30.0,"frames":[]}"#,
            )
            .unwrap();
            let resp_ptr = rallypaw_analyze_session_json(req.as_ptr());
            let resp = CStr::from_ptr(resp_ptr).to_str().unwrap().to_string();
            rallypaw_free_string(resp_ptr);
            assert!(resp.contains("\"session_id\":\"s_ffi\""));
            assert!(resp.contains("\"match_format\":\"doubles\""));
        }
    }
}
