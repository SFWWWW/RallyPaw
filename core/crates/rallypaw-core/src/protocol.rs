use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use thiserror::Error;

#[derive(Debug, Error)]
pub enum ProtocolError {
    #[error("JSON parse error: {0}")]
    Json(#[from] serde_json::Error),
    #[error("unsupported protocol_version '{0}', expected '2.0'")]
    UnsupportedVersion(String),
    #[error("validation error: {0}")]
    Validation(String),
}

pub type ExtensionsMap = BTreeMap<String, serde_json::Value>;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct IdentityMetadataV2 {
    #[serde(default)]
    pub account_id: Option<String>,
    #[serde(default)]
    pub project_id: Option<String>,
    #[serde(default)]
    pub analysis_uuid: Option<String>,
    #[serde(default)]
    pub source_device_id: Option<String>,
    #[serde(default)]
    pub revision: u64,
    #[serde(default)]
    pub created_at: Option<String>,
    #[serde(default)]
    pub updated_at: Option<String>,
    #[serde(default)]
    pub deleted_at: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ClockSyncModelV2 {
    pub method: String,
    pub scale: f64,
    pub offset_us: f64,
    #[serde(default)]
    pub residual_ms: Option<f64>,
    #[serde(default)]
    pub matched_events: u64,
    #[serde(default)]
    pub reference_clock_id: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CameraSpecV2 {
    pub camera_id: String,
    pub role: String,
    #[serde(default)]
    pub asset_id: Option<String>,
    pub fps: f64,
    pub width: u32,
    pub height: u32,
    #[serde(default)]
    pub total_frames: Option<u64>,
    #[serde(default)]
    pub duration_sec: Option<f64>,
    #[serde(default)]
    pub calibration: Option<serde_json::Value>,
    pub clock_sync: ClockSyncModelV2,
    #[serde(default)]
    pub extensions: ExtensionsMap,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FrameStorageV2 {
    pub format: String,
    pub asset_id: String,
    pub quantization: String,
    #[serde(default)]
    pub default_keypoint_schema: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ManifestV2 {
    pub protocol_version: String,
    pub session_id: String,
    pub match_format: String,
    #[serde(default)]
    pub identity: Option<IdentityMetadataV2>,
    pub cameras: Vec<CameraSpecV2>,
    pub keypoint_schemas: BTreeMap<String, serde_json::Value>,
    #[serde(default)]
    pub models: Vec<serde_json::Value>,
    pub frame_storage: FrameStorageV2,
    #[serde(default)]
    pub plugins: Vec<serde_json::Value>,
    #[serde(default)]
    pub migration: Option<serde_json::Value>,
    #[serde(default)]
    pub extensions: ExtensionsMap,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EntityV2 {
    pub entity_id: String,
    pub track_id: u64,
    pub kind: String,
    pub court_side: String,
    #[serde(default)]
    pub team_id: Option<String>,
    pub role: String,
    #[serde(default = "default_confidence")]
    pub confidence: f64,
    #[serde(default)]
    pub bbox: Option<[f64; 4]>,
    #[serde(default)]
    pub foot_image: Option<[f64; 2]>,
    #[serde(default)]
    pub foot_court: Option<[f64; 2]>,
    #[serde(default)]
    pub velocity_court: Option<[f64; 2]>,
    #[serde(default)]
    pub speed_mps: Option<f64>,
    #[serde(default)]
    pub keypoint_schema: Option<String>,
    #[serde(default)]
    pub keypoints: Option<Vec<[f64; 3]>>,
    #[serde(default)]
    pub extensions: ExtensionsMap,
}

fn default_confidence() -> f64 {
    1.0
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ShuttlecockV2 {
    pub track_id: u64,
    pub image: [f64; 2],
    #[serde(default)]
    pub bbox: Option<[f64; 4]>,
    #[serde(default)]
    pub court_2d: Option<[f64; 2]>,
    #[serde(default)]
    pub world_3d: Option<[f64; 3]>,
    #[serde(default = "default_confidence")]
    pub confidence: f64,
    #[serde(default)]
    pub is_interpolated: bool,
    #[serde(default)]
    pub extensions: ExtensionsMap,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FrameV2 {
    pub protocol_version: String,
    pub session_id: String,
    pub camera_id: String,
    pub frame_index: u64,
    pub pts_us: u64,
    pub host_ts_us: i64,
    pub detect_frame: bool,
    #[serde(default)]
    pub rally_id: Option<u64>,
    pub entities: Vec<EntityV2>,
    pub shuttlecocks: Vec<ShuttlecockV2>,
    #[serde(default)]
    pub extensions: ExtensionsMap,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AssetEntryV2 {
    pub asset_id: String,
    pub kind: String,
    pub relative_key: String,
    pub sha256: String,
    pub size_bytes: u64,
    pub mime_type: String,
    #[serde(default)]
    pub camera_id: Option<String>,
    #[serde(default)]
    pub extensions: ExtensionsMap,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AssetsManifestV2 {
    pub protocol_version: String,
    pub session_id: String,
    pub assets: Vec<AssetEntryV2>,
    #[serde(default)]
    pub extensions: ExtensionsMap,
}

pub fn validate_manifest_json(raw: &str) -> Result<ManifestV2, ProtocolError> {
    let manifest: ManifestV2 = serde_json::from_str(raw)?;
    if manifest.protocol_version != "2.0" {
        return Err(ProtocolError::UnsupportedVersion(manifest.protocol_version));
    }
    if manifest.cameras.is_empty() {
        return Err(ProtocolError::Validation("cameras must not be empty".into()));
    }
    for cam in &manifest.cameras {
        if cam.fps <= 0.0 || cam.clock_sync.scale <= 0.0 {
            return Err(ProtocolError::Validation(format!(
                "camera '{}' has invalid fps or clock_sync.scale",
                cam.camera_id
            )));
        }
    }
    Ok(manifest)
}

pub fn validate_frame_json(raw: &str) -> Result<FrameV2, ProtocolError> {
    let frame: FrameV2 = serde_json::from_str(raw)?;
    if frame.protocol_version != "2.0" {
        return Err(ProtocolError::UnsupportedVersion(frame.protocol_version));
    }
    for ent in &frame.entities {
        if !(0.0..=1.0).contains(&ent.confidence) {
            return Err(ProtocolError::Validation(format!(
                "entity '{}' confidence out of [0, 1]",
                ent.entity_id
            )));
        }
        if let Some(kps) = &ent.keypoints {
            for kp in kps {
                if !(0.0..=1.0).contains(&kp[2]) {
                    return Err(ProtocolError::Validation(format!(
                        "entity '{}' keypoint confidence out of [0, 1]",
                        ent.entity_id
                    )));
                }
            }
        }
    }
    Ok(frame)
}

pub fn validate_assets_json(raw: &str) -> Result<AssetsManifestV2, ProtocolError> {
    let manifest: AssetsManifestV2 = serde_json::from_str(raw)?;
    if manifest.protocol_version != "2.0" {
        return Err(ProtocolError::UnsupportedVersion(manifest.protocol_version));
    }
    for asset in &manifest.assets {
        if asset.relative_key.starts_with('/')
            || asset.relative_key.contains("..")
            || asset.relative_key.contains(':')
        {
            return Err(ProtocolError::Validation(format!(
                "asset '{}' relative_key must be a safe relative POSIX path: {}",
                asset.asset_id, asset.relative_key
            )));
        }
        if asset.sha256.len() != 64 || !asset.sha256.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) {
            return Err(ProtocolError::Validation(format!(
                "asset '{}' has invalid lowercase hex sha256",
                asset.asset_id
            )));
        }
    }
    Ok(manifest)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validates_golden_fixtures_from_protocol_v2() {
        let manifest_raw = include_str!("../../../../protocol/v2/fixtures/manifest_doubles_multicam.json");
        let manifest = validate_manifest_json(manifest_raw).unwrap();
        assert_eq!(manifest.cameras.len(), 2);
        assert_eq!(manifest.match_format, "doubles");

        let frame_raw = include_str!("../../../../protocol/v2/fixtures/frame_doubles_full_kps.json");
        let frame = validate_frame_json(frame_raw).unwrap();
        assert_eq!(frame.entities.len(), 4);
        assert_eq!(frame.entities[0].keypoints.as_ref().unwrap().len(), 17);

        let assets_raw = include_str!("../../../../protocol/v2/fixtures/assets_sample.json");
        let assets = validate_assets_json(assets_raw).unwrap();
        assert_eq!(assets.assets.len(), 2);
    }

    #[test]
    fn rejects_absolute_asset_path() {
        let bad = r#"{"protocol_version":"2.0","session_id":"s1","assets":[{"asset_id":"a","kind":"source_video","relative_key":"/tmp/a.mp4","sha256":"0000000000000000000000000000000000000000000000000000000000000000","size_bytes":1,"mime_type":"video/mp4"}]}"#;
        assert!(validate_assets_json(bad).is_err());
    }
}
