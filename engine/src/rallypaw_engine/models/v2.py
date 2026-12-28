"""Pydantic v2 data models strictly aligned with protocol/v2/schemas/*.schema.json."""

from __future__ import annotations

from typing import Any, Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator

CourtSide = Literal["upper", "lower", "unknown"]
MatchFormat = Literal["singles", "doubles", "drill", "unknown"]
EntityKind = Literal["player", "official", "unknown"]
EntityRole = Literal[
    "singles",
    "doubles_front",
    "doubles_back",
    "partner",
    "opponent_1",
    "opponent_2",
    "coach",
    "unknown",
]
ShotType = Literal[
    "serve_short",
    "serve_deep",
    "clear",
    "drop",
    "smash",
    "drive",
    "lift",
    "net_shot",
    "unknown",
]
ClockSyncMethod = Literal["monotonic", "sync_led", "imu_xcorr", "ntp_4ts", "manual"]
CameraRole = Literal["primary_third_person", "side_view", "pov", "overhead", "other"]
FrameStorageFormat = Literal["parquet", "jsonl", "jsonl.zst", "hdf5"]
QuantizationMode = Literal["none", "float16", "int16_subpx"]
PluginKind = Literal["frame_source", "detector", "analyzer", "sink", "sync_calibrator"]
JobMode = Literal["offline_video", "batch_video", "realtime_stream", "recompute_analytics"]
JobStatus = Literal["queued", "running", "completed", "failed", "canceled"]
StreamEventType = Literal[
    "job_progress",
    "job_completed",
    "job_failed",
    "vision_frame",
    "hit_detected",
    "rally_state_changed",
    "plugin_telemetry",
    "heartbeat",
]

ExtensionsDict = dict[str, dict[str, Any]]


class StrictModel(BaseModel):
    model_config = ConfigDict(extra="forbid")


class KeypointSchemaV2(StrictModel):
    name: str
    num_keypoints: int = Field(ge=1)
    names: list[str]
    skeleton_edges: list[tuple[int, int]]
    coordinate_space: Literal["image_px", "normalized"] = "image_px"


COCO17_SCHEMA = KeypointSchemaV2(
    name="coco17",
    num_keypoints=17,
    names=[
        "nose",
        "left_eye",
        "right_eye",
        "left_ear",
        "right_ear",
        "left_shoulder",
        "right_shoulder",
        "left_elbow",
        "right_elbow",
        "left_wrist",
        "right_wrist",
        "left_hip",
        "right_hip",
        "left_knee",
        "right_knee",
        "left_ankle",
        "right_ankle",
    ],
    skeleton_edges=[
        (5, 6),
        (5, 7),
        (7, 9),
        (6, 8),
        (8, 10),
        (5, 11),
        (6, 12),
        (11, 12),
        (11, 13),
        (13, 15),
        (12, 14),
        (14, 16),
    ],
    coordinate_space="image_px",
)


class IdentityMetadataV2(StrictModel):
    account_id: str | None = None
    project_id: str | None = None
    analysis_uuid: str | None = None
    source_device_id: str | None = None
    revision: int = Field(default=0, ge=0)
    created_at: str | None = None
    updated_at: str | None = None
    deleted_at: str | None = None


class ClockSyncModelV2(StrictModel):
    method: ClockSyncMethod = "monotonic"
    scale: float = Field(default=1.0, gt=0.0)
    offset_us: float = 0.0
    residual_ms: float | None = Field(default=0.0, ge=0.0)
    matched_events: int = Field(default=0, ge=0)
    reference_clock_id: str | None = None


class CourtCalibrationV2(StrictModel):
    court_width_m: float = Field(default=6.10, gt=0.0)
    court_length_m: float = Field(default=13.40, gt=0.0)
    corners: list[tuple[float, float]] = Field(min_length=4, max_length=4)
    roi_corners: list[tuple[float, float]] | None = None
    mid_height_px: int | None = None
    image_to_court_h: list[float] | None = None
    court_to_image_h: list[float] | None = None
    camera_proj_3x4: list[float] | None = None
    focal_length_px: float | None = None
    auto_detected: bool = False
    score: float | None = None


class CameraSpecV2(StrictModel):
    camera_id: str
    role: CameraRole = "primary_third_person"
    asset_id: str | None = None
    fps: float = Field(gt=0.0)
    width: int = Field(ge=1)
    height: int = Field(ge=1)
    total_frames: int | None = Field(default=None, ge=0)
    duration_sec: float | None = Field(default=None, ge=0.0)
    calibration: CourtCalibrationV2 | None = None
    clock_sync: ClockSyncModelV2 = Field(default_factory=ClockSyncModelV2)
    extensions: ExtensionsDict = Field(default_factory=dict)


class ModelSpecV2(StrictModel):
    role: Literal["pose", "ball", "court", "racket", "person_det", "custom"]
    model_id: str
    runtime: str
    input_shape: list[int] | None = None
    checksum: str | None = None
    plugin_id: str | None = None


class FrameStorageV2(StrictModel):
    format: FrameStorageFormat = "parquet"
    asset_id: str = "asset_frames"
    quantization: QuantizationMode = "float16"
    default_keypoint_schema: str | None = "coco17"


class PluginRecordV2(StrictModel):
    plugin_id: str
    version: str
    kind: PluginKind
    config: dict[str, Any] = Field(default_factory=dict)


class MigrationRecordV2(StrictModel):
    source_schema_version: str
    imported_at: str
    notes: str = ""


class ManifestV2(StrictModel):
    protocol_version: Literal["2.0"] = "2.0"
    session_id: str
    match_format: MatchFormat = "singles"
    identity: IdentityMetadataV2 = Field(default_factory=IdentityMetadataV2)
    cameras: list[CameraSpecV2] = Field(min_length=1)
    keypoint_schemas: dict[str, KeypointSchemaV2] = Field(
        default_factory=lambda: {"coco17": COCO17_SCHEMA}
    )
    models: list[ModelSpecV2] = Field(default_factory=list)
    frame_storage: FrameStorageV2 = Field(default_factory=FrameStorageV2)
    plugins: list[PluginRecordV2] = Field(default_factory=list)
    migration: MigrationRecordV2 | None = None
    extensions: ExtensionsDict = Field(default_factory=dict)


class EntityV2(StrictModel):
    entity_id: str
    track_id: int = Field(ge=0)
    kind: EntityKind = "player"
    court_side: CourtSide = "unknown"
    team_id: str | None = None
    role: EntityRole = "unknown"
    confidence: float = Field(default=1.0, ge=0.0, le=1.0)
    bbox: tuple[float, float, float, float] | None = None
    foot_image: tuple[float, float] | None = None
    foot_court: tuple[float, float] | None = None
    velocity_court: tuple[float, float] | None = None
    speed_mps: float | None = Field(default=None, ge=0.0)
    keypoint_schema: str | None = None
    keypoints: list[tuple[float, float, float]] | None = None
    extensions: ExtensionsDict = Field(default_factory=dict)


class ShuttlecockV2(StrictModel):
    track_id: int = Field(default=0, ge=0)
    image: tuple[float, float]
    bbox: tuple[float, float, float, float] | None = None
    court_2d: tuple[float, float] | None = None
    world_3d: tuple[float, float, float] | None = None
    confidence: float = Field(default=1.0, ge=0.0, le=1.0)
    is_interpolated: bool = False
    extensions: ExtensionsDict = Field(default_factory=dict)


class FrameV2(StrictModel):
    protocol_version: Literal["2.0"] = "2.0"
    session_id: str
    camera_id: str = "cam_primary"
    frame_index: int = Field(ge=0)
    pts_us: int = Field(ge=0)
    host_ts_us: int
    detect_frame: bool = True
    rally_id: int | None = None
    entities: list[EntityV2] = Field(default_factory=list)
    shuttlecocks: list[ShuttlecockV2] = Field(default_factory=list)
    extensions: ExtensionsDict = Field(default_factory=dict)


class LandingZoneGridV2(StrictModel):
    grid_counts: list[int] = Field(default_factory=lambda: [0] * 9, min_length=9, max_length=9)
    grid_ratios: list[float] = Field(default_factory=lambda: [0.0] * 9, min_length=9, max_length=9)
    spread_entropy: float = Field(default=0.0, ge=0.0)
    in_singles_count: int = Field(default=0, ge=0)
    in_doubles_count: int = Field(default=0, ge=0)
    out_count: int = Field(default=0, ge=0)
    out_directions: dict[str, int] = Field(default_factory=dict)


class Point3DSampleV2(StrictModel):
    x: float
    y: float
    z: float = Field(ge=0.0)
    time_sec: float = Field(ge=0.0)


class Trajectory3DProfileV2(StrictModel):
    points_3d: list[Point3DSampleV2]
    launch_speed_3d_kmh: float = Field(ge=0.0)
    launch_elevation_deg: float
    apex_height_m: float = Field(ge=0.0)
    net_clearance_m: float | None = None
    reprojection_error_px: float = Field(ge=0.0)
    estimated_drag_length_m: float = Field(gt=0.0)


class EntityRallyStatsV2(StrictModel):
    distance_m: float = Field(default=0.0, ge=0.0)
    avg_speed_mps: float = Field(default=0.0, ge=0.0)
    max_speed_mps: float = Field(default=0.0, ge=0.0)


class RallySummaryV2(StrictModel):
    rally_id: int = Field(ge=0)
    start_frame: int = Field(ge=0)
    end_frame: int = Field(ge=0)
    start_host_ts_us: int
    end_host_ts_us: int
    duration_sec: float = Field(ge=0.0)
    hit_count: int = Field(ge=0)
    winner_side: CourtSide = "unknown"
    entity_stats: dict[str, EntityRallyStatsV2] = Field(default_factory=dict)
    extensions: ExtensionsDict = Field(default_factory=dict)


class HitEventV2(StrictModel):
    shot_id: str
    rally_id: int | None = None
    frame_index: int = Field(ge=0)
    host_ts_us: int
    camera_id: str = "cam_primary"
    hitter_entity_id: str
    hitter_side: CourtSide
    ball_image: tuple[float, float]
    hit_court: tuple[float, float]
    player_positions: dict[str, tuple[float, float]] = Field(default_factory=dict)
    outbound_speed_px_s: float = Field(default=0.0, ge=0.0)
    direction_change_deg: float = Field(default=0.0, ge=0.0)
    confidence: float = Field(default=0.0, ge=0.0, le=1.0)
    extensions: ExtensionsDict = Field(default_factory=dict)


class LandingPointV2(StrictModel):
    court: tuple[float, float]
    image: tuple[float, float] | None = None
    target_half: CourtSide
    in_singles: bool
    in_doubles: bool
    is_terminal: bool


class ShotSegmentV2(StrictModel):
    shot_id: str
    rally_id: int | None = None
    start_frame: int = Field(ge=0)
    end_frame: int = Field(ge=0)
    start_host_ts_us: int
    end_host_ts_us: int
    hitter_entity_id: str
    hitter_side: CourtSide
    shot_type: ShotType = "unknown"
    serve_zone: int | None = Field(default=None, ge=1, le=5)
    is_cross_court: bool = False
    is_terminal: bool = False
    flight_duration_sec: float = Field(default=0.0, ge=0.0)
    court_distance_m: float = Field(default=0.0, ge=0.0)
    avg_court_speed_mps: float = Field(default=0.0, ge=0.0)
    arc_ratio: float = 0.0
    shot_confidence: float = Field(default=0.0, ge=0.0, le=1.0)
    estimated_launch_speed_kmh: float | None = None
    avg_flight_speed_kmh: float | None = None
    speed_confidence: float = Field(default=0.0, ge=0.0, le=1.0)
    court_points: list[tuple[float, float]] = Field(default_factory=list)
    landing_point: LandingPointV2 | None = None
    trajectory_3d: Trajectory3DProfileV2 | None = None
    extensions: ExtensionsDict = Field(default_factory=dict)


class LandingZonesBundleV2(StrictModel):
    overall: LandingZoneGridV2 = Field(default_factory=LandingZoneGridV2)
    upper_half: LandingZoneGridV2 = Field(default_factory=LandingZoneGridV2)
    lower_half: LandingZoneGridV2 = Field(default_factory=LandingZoneGridV2)


class EntityTacticsV2(StrictModel):
    court_side: CourtSide
    avg_move_distance_m: float = Field(default=0.0, ge=0.0)
    efficiency_score: float = Field(default=0.0, ge=0.0, le=100.0)
    step_directness: float = Field(default=0.0, ge=0.0, le=1.0)
    arrival_quality: float = Field(default=0.0, ge=0.0, le=1.0)
    shot_type_counts: dict[str, int] = Field(default_factory=dict)
    avg_launch_speed_kmh: float | None = None
    avg_net_clearance_m: float | None = None
    extensions: ExtensionsDict = Field(default_factory=dict)


class BiomechanicsSampleV2(StrictModel):
    shot_id: str
    frame_index: int = Field(ge=0)
    host_ts_us: int
    entity_id: str
    court_side: CourtSide
    shot_type: ShotType = "unknown"
    dominant_hand: Literal["left", "right", "unknown"] = "unknown"
    elbow_extension_deg: float | None = None
    contact_height_ratio: float | None = None
    forearm_snap_vel_deg_s: float | None = None
    torso_rotation_deg: float | None = None
    preparation_ready: bool = True
    overall_score: float = Field(ge=0.0, le=100.0)
    tips: list[str] = Field(default_factory=list)
    used_full_keypoints: bool = False
    extensions: ExtensionsDict = Field(default_factory=dict)


class BiomechanicsEntitySummaryV2(StrictModel):
    sample_count: int = Field(ge=0)
    avg_overall_score: float = Field(ge=0.0, le=100.0)
    avg_elbow_extension_deg: float | None = None
    avg_contact_height_ratio: float | None = None
    avg_forearm_snap_vel_deg_s: float | None = None
    preparation_ready_ratio: float | None = Field(default=None, ge=0.0, le=1.0)
    top_tips: list[str] = Field(default_factory=list)


class BiomechanicsBundleV2(StrictModel):
    samples: list[BiomechanicsSampleV2] = Field(default_factory=list)
    by_entity: dict[str, BiomechanicsEntitySummaryV2] = Field(default_factory=dict)


class AnalyticsSummaryV2(StrictModel):
    total_rallies: int = Field(default=0, ge=0)
    total_hits: int = Field(default=0, ge=0)
    total_shots: int = Field(default=0, ge=0)
    overall_spread_entropy: float = Field(default=0.0, ge=0.0)
    avg_launch_speed_kmh: float | None = None
    max_launch_speed_kmh: float | None = None
    avg_net_clearance_m: float | None = None
    extensions: ExtensionsDict = Field(default_factory=dict)


class AnalyticsV2(StrictModel):
    protocol_version: Literal["2.0"] = "2.0"
    session_id: str
    match_format: MatchFormat = "singles"
    summary: AnalyticsSummaryV2 = Field(default_factory=AnalyticsSummaryV2)
    rallies: list[RallySummaryV2] = Field(default_factory=list)
    hits: list[HitEventV2] = Field(default_factory=list)
    shots: list[ShotSegmentV2] = Field(default_factory=list)
    landing_zones: LandingZonesBundleV2 = Field(default_factory=LandingZonesBundleV2)
    entity_tactics: dict[str, EntityTacticsV2] = Field(default_factory=dict)
    biomechanics: BiomechanicsBundleV2 = Field(default_factory=BiomechanicsBundleV2)
    extensions: ExtensionsDict = Field(default_factory=dict)

    def active_speed_segment_at_frame(self, frame_index: int) -> ShotSegmentV2 | None:
        """Single source of truth for video HUD speed overlay & chart alignment."""
        for shot in self.shots:
            if shot.start_frame <= frame_index <= shot.end_frame and shot.estimated_launch_speed_kmh is not None:
                return shot
        return None


class AssetEntryV2(StrictModel):
    asset_id: str
    kind: Literal[
        "source_video",
        "proxy_video",
        "annotated_video",
        "frames_parquet",
        "frames_jsonl",
        "frames_hdf5",
        "analytics_json",
        "chart_png",
        "thumbnail_jpg",
        "plugin_artifact",
        "other",
    ]
    relative_key: str = Field(min_length=1)
    sha256: str = Field(pattern=r"^[a-f0-9]{64}$")
    size_bytes: int = Field(ge=0)
    mime_type: str
    camera_id: str | None = None
    extensions: ExtensionsDict = Field(default_factory=dict)

    @field_validator("relative_key")
    @classmethod
    def _validate_relative_key(cls, value: str) -> str:
        if value.startswith("/") or ".." in value or ":" in value or "\\" in value:
            raise ValueError(f"relative_key must be a safe relative POSIX path: {value}")
        return value


class AssetsManifestV2(StrictModel):
    protocol_version: Literal["2.0"] = "2.0"
    session_id: str
    assets: list[AssetEntryV2] = Field(default_factory=list)
    extensions: ExtensionsDict = Field(default_factory=dict)


class JobConfigV2(StrictModel):
    match_format: MatchFormat = "singles"
    source_upload_id: str | None = None
    source_uri: str | None = None
    camera_id: str = "cam_primary"
    corners: list[tuple[float, float]] | None = None
    frame_stride: int = Field(default=1, ge=1)
    pose_interval: int = Field(default=1, ge=1)
    frame_storage_format: Literal["parquet", "jsonl", "jsonl.zst"] = "parquet"
    render_annotated_video: bool = False
    vram_budget_mb: int = Field(default=6144, ge=256)
    enabled_plugins: list[str] = Field(default_factory=list)
    plugin_configs: dict[str, dict[str, Any]] = Field(default_factory=dict)
    extensions: ExtensionsDict = Field(default_factory=dict)


class JobV2(StrictModel):
    protocol_version: Literal["2.0"] = "2.0"
    job_id: str
    session_id: str | None = None
    mode: JobMode = "offline_video"
    status: JobStatus = "queued"
    progress: float = Field(default=0.0, ge=0.0, le=1.0)
    stage: str = "queued"
    frames_processed: int = Field(default=0, ge=0)
    total_frames: int | None = Field(default=None, ge=0)
    created_at: str
    started_at: str | None = None
    completed_at: str | None = None
    error: str | None = None
    identity: IdentityMetadataV2 = Field(default_factory=IdentityMetadataV2)
    config: JobConfigV2 = Field(default_factory=JobConfigV2)
    result_bundle_uri: str | None = None
    extensions: ExtensionsDict = Field(default_factory=dict)


class StreamEventV2(StrictModel):
    protocol_version: Literal["2.0"] = "2.0"
    event_type: StreamEventType
    seq: int = Field(ge=0)
    session_id: str | None = None
    job_id: str | None = None
    camera_id: str | None = None
    host_ts_us: int
    payload: dict[str, Any] = Field(default_factory=dict)
    extensions: ExtensionsDict = Field(default_factory=dict)


class DiscoveryAnnouncementV2(StrictModel):
    protocol_version: Literal["2.0"] = "2.0"
    node_id: str
    node_name: str
    host: str
    port: int = Field(ge=1, le=65535)
    gpu_name: str | None = None
    vram_mb: int | None = None
    capabilities: list[str] = Field(default_factory=list)
    auth_mode: Literal["lan_pairing_token", "account_jwt"] = "lan_pairing_token"


class PairingCodeCreatedV2(StrictModel):
    protocol_version: Literal["2.0"] = "2.0"
    code: str = Field(pattern=r"^[0-9]{6}$")
    expires_at: str
    node_id: str


class PairingClaimRequestV2(StrictModel):
    code: str = Field(pattern=r"^[0-9]{6}$")
    client_device_id: str
    client_name: str
    platform: str = "unknown"


class PairingClaimResponseV2(StrictModel):
    protocol_version: Literal["2.0"] = "2.0"
    access_token: str = Field(min_length=16)
    token_type: Literal["Bearer"] = "Bearer"
    node_id: str
    client_device_id: str
    expires_at: str
