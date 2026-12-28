//! `rallypaw-core` — Shared deterministic domain kernel for RallyPaw v1.1.0+.
//!
//! Pure Rust library with zero Python/UI dependencies targeting:
//! - Desktop PC Engine & Research pipelines via PyO3 (`rallypaw-core-py`)
//! - Future mobile native/cross-platform builds via stable C-ABI (`c_abi.rs`) / UniFFI

pub mod analytics;
pub mod c_abi;
pub mod court;
pub mod physics3d;
pub mod protocol;
pub mod sync;
pub mod tracker;

pub use analytics::{compute_session_analytics, AnalyticsV2};
pub use court::{
    compute_expanded_roi, CourtConstants, CourtCorners, CourtMapper, HomographyMatrix, Point2D,
    ProjectedCourtLine, Rect2D,
};
pub use physics3d::{
    MonoTrack3DSolver, MonocularCourtCamera, Observation2D, Point3D, ShotType, Trajectory3DProfile,
};
pub use protocol::{
    validate_assets_json, validate_frame_json, validate_manifest_json, AssetsManifestV2,
    ClockSyncModelV2, EntityV2, FrameV2, IdentityMetadataV2, ManifestV2, ProtocolError,
    ShuttlecockV2,
};
pub use sync::{
    compute_four_timestamp_sync, detect_sync_led_pulses, fit_sync_alignment, FourTimestampSync,
    SyncAlignmentModel,
};
pub use tracker::{
    BallDetectionInput, MultiEntityPlayerTracker, PoseDetectionInput, ShuttlecockTracker,
};
