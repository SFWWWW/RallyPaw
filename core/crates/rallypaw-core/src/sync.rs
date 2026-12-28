use serde::{Deserialize, Serialize};
use thiserror::Error;

#[derive(Debug, Error)]
pub enum SyncError {
    #[error("at least one matched sync event is required for clock alignment")]
    NoMatchedEvents,
}

/// Linear clock mapping: master_ts_us = scale * source_ts_us + offset_us.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct SyncAlignmentModel {
    pub scale: f64,
    pub offset_us: f64,
    pub residual_ms: f64,
    pub matched_events: usize,
}

impl SyncAlignmentModel {
    pub fn identity() -> Self {
        Self {
            scale: 1.0,
            offset_us: 0.0,
            residual_ms: 0.0,
            matched_events: 0,
        }
    }

    pub fn map_to_master_us(&self, source_ts_us: i64) -> i64 {
        (self.scale * (source_ts_us as f64) + self.offset_us).round() as i64
    }
}

/// NTP-style 4-timestamp clock offset and round-trip latency result (microseconds).
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct FourTimestampSync {
    pub offset_us: f64,
    pub rtt_us: f64,
}

/// Compute device-to-host clock offset & RTT from 4 microsecond timestamps:
/// RTT = (t4 - t1) - (t3 - t2), offset = ((t2 - t1) + (t3 - t4)) / 2.
pub fn compute_four_timestamp_sync(
    t1_device_us: i64,
    t2_host_rx_us: i64,
    t3_host_tx_us: i64,
    t4_device_rx_us: i64,
) -> FourTimestampSync {
    let rtt = ((t4_device_rx_us - t1_device_us) - (t3_host_tx_us - t2_host_rx_us)) as f64;
    let offset =
        (((t2_host_rx_us - t1_device_us) + (t3_host_tx_us - t4_device_rx_us)) as f64) * 0.5;
    FourTimestampSync {
        offset_us: offset,
        rtt_us: rtt,
    }
}

/// Detect rising-edge timestamps (us) of optical sync LED flashes from ROI luminance series.
pub fn detect_sync_led_pulses(
    luminance_series: &[f64],
    fps: f64,
    z_threshold: f64,
    min_separation_s: f64,
) -> Vec<i64> {
    if luminance_series.len() < 5 || fps <= 0.0 {
        return Vec::new();
    }
    let mut sorted = luminance_series.to_vec();
    sorted.sort_by(|a, b| a.total_cmp(b));
    let median = if sorted.len() % 2 == 1 {
        sorted[sorted.len() / 2]
    } else {
        0.5 * (sorted[sorted.len() / 2 - 1] + sorted[sorted.len() / 2])
    };

    let mut abs_dev: Vec<f64> = luminance_series
        .iter()
        .map(|&v| (v - median).abs())
        .collect();
    abs_dev.sort_by(|a, b| a.total_cmp(b));
    let mad = if abs_dev.len() % 2 == 1 {
        abs_dev[abs_dev.len() / 2]
    } else {
        0.5 * (abs_dev[abs_dev.len() / 2 - 1] + abs_dev[abs_dev.len() / 2])
    };

    let mean = luminance_series.iter().sum::<f64>() / (luminance_series.len() as f64);
    let var = luminance_series
        .iter()
        .map(|&v| (v - mean).powi(2))
        .sum::<f64>()
        / (luminance_series.len() as f64);
    let std = var.sqrt();
    let sigma = (1.4826 * mad).max(std * 0.25).max(1e-6);

    let min_sep_frames = ((min_separation_s * fps).round() as isize).max(1);
    let mut pulses = Vec::new();
    let mut last_idx: isize = -min_sep_frames - 1;

    for i in 1..luminance_series.len() {
        let cur_high = (luminance_series[i] - median) > (z_threshold * sigma);
        let prev_high = (luminance_series[i - 1] - median) > (z_threshold * sigma);
        if cur_high && !prev_high && ((i as isize) - last_idx) >= min_sep_frames {
            let ts_us = (((i as f64) / fps) * 1_000_000.0).round() as i64;
            pulses.push(ts_us);
            last_idx = i as isize;
        }
    }
    pulses
}

/// Fit centered least-squares offset (1 pulse) or offset + crystal drift slope (>=2 pulses).
pub fn fit_sync_alignment(
    source_pulses_us: &[i64],
    master_pulses_us: &[i64],
) -> Result<SyncAlignmentModel, SyncError> {
    let n = source_pulses_us.len().min(master_pulses_us.len());
    if n == 0 {
        return Err(SyncError::NoMatchedEvents);
    }

    if n == 1 {
        let offset = (master_pulses_us[0] - source_pulses_us[0]) as f64;
        return Ok(SyncAlignmentModel {
            scale: 1.0,
            offset_us: offset,
            residual_ms: 0.0,
            matched_events: 1,
        });
    }

    let s0 = source_pulses_us[0] as f64;
    let d0 = master_pulses_us[0] as f64;
    let ds: Vec<f64> = source_pulses_us[..n].iter().map(|&v| v as f64 - s0).collect();
    let dd: Vec<f64> = master_pulses_us[..n].iter().map(|&v| v as f64 - d0).collect();

    let min_s = ds.iter().copied().fold(f64::INFINITY, f64::min);
    let max_s = ds.iter().copied().fold(f64::NEG_INFINITY, f64::max);
    if (max_s - min_s).abs() < 1.0 {
        let avg_offset = (0..n)
            .map(|i| (master_pulses_us[i] - source_pulses_us[i]) as f64)
            .sum::<f64>()
            / (n as f64);
        return Ok(SyncAlignmentModel {
            scale: 1.0,
            offset_us: avg_offset,
            residual_ms: 0.0,
            matched_events: n,
        });
    }

    let mean_ds = ds.iter().sum::<f64>() / (n as f64);
    let mean_dd = dd.iter().sum::<f64>() / (n as f64);

    let mut cov = 0.0;
    let mut var = 0.0;
    for i in 0..n {
        let x = ds[i] - mean_ds;
        let y = dd[i] - mean_dd;
        cov += x * y;
        var += x * x;
    }

    let scale = if var.abs() > 1e-12 { cov / var } else { 1.0 };
    let intercept = mean_dd - scale * mean_ds;
    let offset_us = d0 + intercept - scale * s0;

    let mut sq_err = 0.0;
    for i in 0..n {
        let pred = scale * (source_pulses_us[i] as f64) + offset_us;
        let err = pred - (master_pulses_us[i] as f64);
        sq_err += err * err;
    }
    let residual_ms = (sq_err / (n as f64)).sqrt() / 1000.0;

    Ok(SyncAlignmentModel {
        scale,
        offset_us,
        residual_ms,
        matched_events: n,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn four_timestamp_sync_exact() {
        // Host is 5_000_000 us ahead of device, 1-way delay = 600 us
        let res = compute_four_timestamp_sync(1_000_000, 6_000_600, 6_000_800, 1_001_400);
        assert!((res.offset_us - 5_000_000.0).abs() < 1e-6);
        assert!((res.rtt_us - 1_200.0).abs() < 1e-6);
    }

    #[test]
    fn sync_led_drift_recovery() {
        let src = [1_000_000_i64, 11_000_000, 21_000_000, 31_000_000];
        let master: Vec<i64> = src
            .iter()
            .map(|&s| ((s as f64) * 1.00005 + 1_735_327_800_000_000.0).round() as i64)
            .collect();
        let model = fit_sync_alignment(&src, &master).unwrap();
        assert!((model.scale - 1.00005).abs() < 1e-7);
        assert!(model.residual_ms < 0.01);
        assert_eq!(model.map_to_master_us(src[2]), master[2]);
    }

    #[test]
    fn detect_pulses_finds_flashes() {
        let mut luma = vec![20.0_f64; 120];
        luma[15] = 220.0;
        luma[16] = 210.0;
        luma[75] = 230.0;
        let pulses = detect_sync_led_pulses(&luma, 30.0, 4.0, 1.0);
        assert_eq!(pulses.len(), 2);
        assert_eq!(pulses[0], 500_000);
        assert_eq!(pulses[1], 2_500_000);
    }
}
