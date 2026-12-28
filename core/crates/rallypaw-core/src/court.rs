use serde::{Deserialize, Serialize};
use thiserror::Error;

/// Standard BWF badminton court dimensions and geometry constants (meters).
pub struct CourtConstants;

impl CourtConstants {
    pub const COURT_WIDTH: f64 = 6.10;
    pub const COURT_LENGTH: f64 = 13.40;
    pub const SINGLES_MARGIN: f64 = 0.46;
    pub const BACK_SERVICE_OFFSET: f64 = 0.76;
    pub const SERVICE_LINE_FROM_NET: f64 = 1.98;
    pub const NET_Y: f64 = Self::COURT_LENGTH / 2.0;
    pub const NET_HEIGHT: f64 = 1.524;
    pub const PLAYER_COURT_FILTER_MARGIN: f64 = 0.75;
}

#[derive(Debug, Error)]
pub enum CourtError {
    #[error("degenerate or singular court corners cannot form a valid homography")]
    DegenerateHomography,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Point2D {
    pub x: f64,
    pub y: f64,
}

impl Point2D {
    pub const fn new(x: f64, y: f64) -> Self {
        Self { x, y }
    }

    pub fn distance_to(self, other: Self) -> f64 {
        let dx = self.x - other.x;
        let dy = self.y - other.y;
        (dx * dx + dy * dy).sqrt()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Rect2D {
    pub x1: f64,
    pub y1: f64,
    pub x2: f64,
    pub y2: f64,
}

impl Rect2D {
    pub fn corner_pairs(&self) -> [[f64; 2]; 4] {
        [
            [self.x1, self.y1],
            [self.x2, self.y1],
            [self.x2, self.y2],
            [self.x1, self.y2],
        ]
    }
}

/// Ordered court corners: [top_left, top_right, bottom_right, bottom_left].
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct CourtCorners {
    pub top_left: Point2D,
    pub top_right: Point2D,
    pub bottom_right: Point2D,
    pub bottom_left: Point2D,
}

impl CourtCorners {
    pub fn from_array(pts: [Point2D; 4]) -> Self {
        Self {
            top_left: pts[0],
            top_right: pts[1],
            bottom_right: pts[2],
            bottom_left: pts[3],
        }
    }

    pub fn as_array(&self) -> [Point2D; 4] {
        [
            self.top_left,
            self.top_right,
            self.bottom_right,
            self.bottom_left,
        ]
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct ProjectedCourtLine {
    pub start: Point2D,
    pub end: Point2D,
    pub weight: f64,
    pub is_net: bool,
}

/// Row-major 3x3 homography matrix solved via partial-pivoted Gauss-Jordan elimination.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct HomographyMatrix {
    pub m: [f64; 9],
}

impl HomographyMatrix {
    pub fn from_point_pairs(src: [Point2D; 4], dst: [Point2D; 4]) -> Option<Self> {
        let mut a = [[0.0_f64; 9]; 8];
        for i in 0..4 {
            let sx = src[i].x;
            let sy = src[i].y;
            let dx = dst[i].x;
            let dy = dst[i].y;

            let r1 = i * 2;
            a[r1][0] = sx;
            a[r1][1] = sy;
            a[r1][2] = 1.0;
            a[r1][6] = -dx * sx;
            a[r1][7] = -dx * sy;
            a[r1][8] = dx;

            let r2 = i * 2 + 1;
            a[r2][3] = sx;
            a[r2][4] = sy;
            a[r2][5] = 1.0;
            a[r2][6] = -dy * sx;
            a[r2][7] = -dy * sy;
            a[r2][8] = dy;
        }

        for col in 0..8 {
            let mut pivot_row = col;
            let mut max_val = a[col][col].abs();
            for row in (col + 1)..8 {
                let v = a[row][col].abs();
                if v > max_val {
                    max_val = v;
                    pivot_row = row;
                }
            }
            if max_val < 1e-12 {
                return None;
            }
            if pivot_row != col {
                a.swap(col, pivot_row);
            }
            let pivot = a[col][col];
            for item in a[col].iter_mut().skip(col) {
                *item /= pivot;
            }
            for row in 0..8 {
                if row == col {
                    continue;
                }
                let factor = a[row][col];
                if factor == 0.0 {
                    continue;
                }
                for j in col..9 {
                    a[row][j] -= factor * a[col][j];
                }
            }
        }

        let mut h = [0.0_f64; 9];
        for i in 0..8 {
            h[i] = a[i][8];
        }
        h[8] = 1.0;
        Some(Self { m: h })
    }

    pub fn transform(&self, p: Point2D) -> Point2D {
        let w = self.m[6] * p.x + self.m[7] * p.y + self.m[8];
        if w.abs() < 1e-12 {
            return Point2D::new(0.0, 0.0);
        }
        Point2D::new(
            (self.m[0] * p.x + self.m[1] * p.y + self.m[2]) / w,
            (self.m[3] * p.x + self.m[4] * p.y + self.m[5]) / w,
        )
    }
}

/// Standard 2D court perspective mapper (1:1 parity with RallyPaw v1.0.6 Dart CourtMapper).
#[derive(Debug, Clone)]
pub struct CourtMapper {
    pub image_corners: CourtCorners,
    pub court_width: f64,
    pub court_length: f64,
    pub image_to_court_matrix: HomographyMatrix,
    pub court_to_image_matrix: HomographyMatrix,
    pub overlay_lines: Vec<ProjectedCourtLine>,
    pub mid_height: i32,
}

impl CourtMapper {
    pub fn new(
        image_corners: CourtCorners,
        court_width: f64,
        court_length: f64,
    ) -> Result<Self, CourtError> {
        let court_pts = [
            Point2D::new(0.0, 0.0),
            Point2D::new(court_width, 0.0),
            Point2D::new(court_width, court_length),
            Point2D::new(0.0, court_length),
        ];
        let img_pts = image_corners.as_array();
        let fwd = HomographyMatrix::from_point_pairs(img_pts, court_pts)
            .ok_or(CourtError::DegenerateHomography)?;
        let inv = HomographyMatrix::from_point_pairs(court_pts, img_pts)
            .ok_or(CourtError::DegenerateHomography)?;

        let mut mapper = Self {
            image_corners,
            court_width,
            court_length,
            image_to_court_matrix: fwd,
            court_to_image_matrix: inv,
            overlay_lines: Vec::with_capacity(13),
            mid_height: 0,
        };
        mapper.compute_court_overlay();
        Ok(mapper)
    }

    pub fn image_to_court(&self, pt: Point2D, round_to_2_decimals: bool) -> Point2D {
        let mapped = self.image_to_court_matrix.transform(pt);
        if !round_to_2_decimals {
            return mapped;
        }
        Point2D::new(
            (mapped.x * 100.0).round() / 100.0,
            (mapped.y * 100.0).round() / 100.0,
        )
    }

    pub fn court_to_image(&self, pt: Point2D, round_to_2_decimals: bool) -> Point2D {
        let mapped = self.court_to_image_matrix.transform(pt);
        if !round_to_2_decimals {
            return mapped;
        }
        Point2D::new(
            (mapped.x * 100.0).round() / 100.0,
            (mapped.y * 100.0).round() / 100.0,
        )
    }

    pub fn is_image_point_on_court(&self, pt: Point2D, margin: f64) -> bool {
        let c = self.image_to_court(pt, false);
        c.x >= -margin
            && c.x <= self.court_width + margin
            && c.y >= -margin
            && c.y <= self.court_length + margin
    }

    fn compute_court_overlay(&mut self) {
        let scale_x = self.court_width / CourtConstants::COURT_WIDTH;
        let scale_y = self.court_length / CourtConstants::COURT_LENGTH;
        let singles_margin = CourtConstants::SINGLES_MARGIN * scale_x;
        let net_y = self.court_length / 2.0;
        let service_top = net_y - CourtConstants::SERVICE_LINE_FROM_NET * scale_y;
        let service_bottom = net_y + CourtConstants::SERVICE_LINE_FROM_NET * scale_y;
        let back_service_top = CourtConstants::BACK_SERVICE_OFFSET * scale_y;
        let back_service_bottom = self.court_length - CourtConstants::BACK_SERVICE_OFFSET * scale_y;
        let center_x = self.court_width / 2.0;

        let line = |a: Point2D, b: Point2D, weight: f64, is_net: bool| ProjectedCourtLine {
            start: self.court_to_image(a, false),
            end: self.court_to_image(b, false),
            weight,
            is_net,
        };

        self.overlay_lines = vec![
            line(Point2D::new(0.0, 0.0), Point2D::new(self.court_width, 0.0), 1.35, false),
            line(
                Point2D::new(self.court_width, 0.0),
                Point2D::new(self.court_width, self.court_length),
                1.35,
                false,
            ),
            line(
                Point2D::new(self.court_width, self.court_length),
                Point2D::new(0.0, self.court_length),
                1.35,
                false,
            ),
            line(
                Point2D::new(0.0, self.court_length),
                Point2D::new(0.0, 0.0),
                1.35,
                false,
            ),
            line(
                Point2D::new(singles_margin, 0.0),
                Point2D::new(singles_margin, self.court_length),
                0.95,
                false,
            ),
            line(
                Point2D::new(self.court_width - singles_margin, 0.0),
                Point2D::new(self.court_width - singles_margin, self.court_length),
                0.95,
                false,
            ),
            line(
                Point2D::new(0.0, back_service_top),
                Point2D::new(self.court_width, back_service_top),
                1.0,
                false,
            ),
            line(
                Point2D::new(0.0, back_service_bottom),
                Point2D::new(self.court_width, back_service_bottom),
                1.0,
                false,
            ),
            line(
                Point2D::new(0.0, service_top),
                Point2D::new(self.court_width, service_top),
                1.15,
                false,
            ),
            line(
                Point2D::new(0.0, service_bottom),
                Point2D::new(self.court_width, service_bottom),
                1.15,
                false,
            ),
            line(
                Point2D::new(center_x, 0.0),
                Point2D::new(center_x, service_top),
                0.8,
                false,
            ),
            line(
                Point2D::new(center_x, service_bottom),
                Point2D::new(center_x, self.court_length),
                0.8,
                false,
            ),
            line(
                Point2D::new(0.0, net_y),
                Point2D::new(self.court_width, net_y),
                0.35,
                true,
            ),
        ];

        let left_mid = self.court_to_image(Point2D::new(0.0, net_y), false);
        let right_mid = self.court_to_image(Point2D::new(self.court_width, net_y), false);
        self.mid_height = ((left_mid.y + right_mid.y) / 2.0).floor() as i32;
    }
}

/// Expand court corners into a player-pose detection ROI bounding rectangle.
pub fn compute_expanded_roi(corners: CourtCorners, image_width: i32, image_height: i32) -> Rect2D {
    let pts = corners.as_array();
    let mut min_x = pts[0].x;
    let mut max_x = pts[0].x;
    let mut min_y = pts[0].y;
    let mut max_y = pts[0].y;
    for p in pts.iter().skip(1) {
        min_x = min_x.min(p.x);
        max_x = max_x.max(p.x);
        min_y = min_y.min(p.y);
        max_y = max_y.max(p.y);
    }
    let width = max_x - min_x;
    let height = max_y - min_y;
    let x1 = (min_x - width * 0.12).clamp(0.0, image_width as f64);
    let x2 = (max_x + width * 0.12).clamp(0.0, image_width as f64);
    let y1 = (min_y - height * 0.28).clamp(0.0, image_height as f64);
    let y2 = (max_y + height * 0.15).clamp(0.0, image_height as f64);
    Rect2D { x1, y1, x2, y2 }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn homography_roundtrip_subpixel_exact() {
        let corners = CourtCorners::from_array([
            Point2D::new(540.0, 220.0),
            Point2D::new(1380.0, 220.0),
            Point2D::new(1660.0, 940.0),
            Point2D::new(260.0, 940.0),
        ]);
        let mapper =
            CourtMapper::new(corners, CourtConstants::COURT_WIDTH, CourtConstants::COURT_LENGTH)
                .unwrap();

        assert_eq!(mapper.overlay_lines.len(), 13);
        let test_court = Point2D::new(3.05, 6.70);
        let img = mapper.court_to_image(test_court, false);
        let back = mapper.image_to_court(img, false);
        assert!(test_court.distance_to(back) < 1e-9);
        assert!(mapper.is_image_point_on_court(img, CourtConstants::PLAYER_COURT_FILTER_MARGIN));
    }
}
