import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:good_badminton_app/core/constants/court_constants.dart';
import 'package:good_badminton_app/data/repositories/court_cache_and_export.dart';
import 'package:good_badminton_app/domain/algorithms/court_mapper.dart';
import 'package:good_badminton_app/domain/algorithms/player_tracker.dart';
import 'package:good_badminton_app/domain/algorithms/rally_detector.dart';
import 'package:good_badminton_app/domain/algorithms/shuttlecock_tracker.dart';
import 'package:good_badminton_app/domain/models/ball_models.dart';
import 'package:good_badminton_app/domain/models/court_models.dart';
import 'package:good_badminton_app/domain/models/detection_record.dart';
import 'package:good_badminton_app/domain/models/frame_data.dart';
import 'package:good_badminton_app/domain/models/point2d.dart';
import 'package:good_badminton_app/domain/models/pose_models.dart';

void main() {
  group('CourtMapper & Homography', () {
    const corners = CourtCorners(
      topLeft: Point2D(426, 385),
      topRight: Point2D(861, 382),
      bottomRight: Point2D(996, 667),
      bottomLeft: Point2D(288, 668),
    );

    test('maps 4 corners accurately between image and standard court space', () {
      final mapper = CourtMapper(corners);
      final tl = mapper.imageToCourt(corners.topLeft);
      final tr = mapper.imageToCourt(corners.topRight);
      final br = mapper.imageToCourt(corners.bottomRight);
      final bl = mapper.imageToCourt(corners.bottomLeft);

      expect(tl.x, closeTo(0.0, 0.02));
      expect(tl.y, closeTo(0.0, 0.02));
      expect(tr.x, closeTo(CourtConstants.courtWidth, 0.02));
      expect(tr.y, closeTo(0.0, 0.02));
      expect(br.x, closeTo(CourtConstants.courtWidth, 0.02));
      expect(br.y, closeTo(CourtConstants.courtLength, 0.02));
      expect(bl.x, closeTo(0.0, 0.02));
      expect(bl.y, closeTo(CourtConstants.courtLength, 0.02));

      // 逆映射往返误差验证
      const courtCenter = Point2D(3.05, 6.7);
      final imgPt = mapper.courtToImage(courtCenter, roundTo2Decimals: false);
      final roundTrip = mapper.imageToCourt(imgPt, roundTo2Decimals: false);
      expect(roundTrip.x, closeTo(courtCenter.x, 1e-4));
      expect(roundTrip.y, closeTo(courtCenter.y, 1e-4));

      // 标准球场 13 条投影线
      expect(mapper.overlayLines.length, 13);
      expect(mapper.midHeight, inInclusiveRange(450, 560));
    });

    test('computeExpandedRoi matches Python padding formula', () {
      final roi = CourtMapper.computeExpandedRoi(corners, 1280, 720);
      // minX=288, maxX=996 -> width=708, padX=floor(708*0.08)=56
      expect(roi.x1, 232);
      expect(roi.y1, 0);
      expect(roi.x2, 1052);
      expect(roi.y2, 719);
    });
  });

  group('ShuttlecockTracker', () {
    test('filters oversized/bad-aspect boxes, enforces velocity gate and resets after 5 misses', () {
      final tracker = ShuttlecockTracker();
      const roi = Rect2D(x1: 100, y1: 0, x2: 900, y2: 720);

      // 合法点
      final p1 = tracker.processCandidates(
        const [
          BallCandidate(
            point: Point2D(400, 300),
            confidence: 0.8,
            width: 12,
            height: 12,
            areaRatio: 0.0002,
            aspectRatio: 1.0,
          ),
          // 面积过大被过滤
          BallCandidate(
            point: Point2D(410, 305),
            confidence: 0.99,
            width: 100,
            height: 100,
            areaRatio: 0.01,
            aspectRatio: 1.0,
          ),
        ],
        roi: roi,
      );
      expect(p1, const Point2D(400, 300));

      // 平滑移动被接受
      final p2 = tracker.updateTrajectory(const Point2D(425, 290), roi: roi);
      expect(p2, const Point2D(425, 290));

      // 超过 220px 异常跳跃被门控拒绝
      final outlier = tracker.updateTrajectory(const Point2D(800, 100), roi: roi);
      expect(outlier, isNull);
      expect(tracker.trajectory.length, 2);

      // 连续丢失超过 5 帧清空轨迹
      for (var i = 0; i < 6; i++) {
        tracker.updateTrajectory(null, roi: roi);
      }
      expect(tracker.trajectory, isEmpty);
      expect(tracker.lastValidPosition, isNull);
    });
  });

  group('PlayerTracker & RallyDetector & Schema 1.0 Export', () {
    PlayerPose makePose(double footX, double footY) {
      final kps = List<Keypoint>.generate(
        17,
        (i) => const Keypoint(x: 0, y: 0, score: 0),
      );
      kps[9] = Keypoint(x: footX - 10, y: footY - 40, score: 0.9);
      kps[10] = Keypoint(x: footX + 10, y: footY - 40, score: 0.9);
      kps[15] = Keypoint(x: footX - 5, y: footY - 10, score: 0.9);
      kps[16] = Keypoint(x: footX + 5, y: footY - 10, score: 0.9);
      return PlayerPose(keypoints: kps, score: 0.95);
    }

    test('filters spectators outside court and computes speed/distance', () {
      const corners = CourtCorners(
        topLeft: Point2D(200, 100),
        topRight: Point2D(800, 100),
        bottomRight: Point2D(800, 700),
        bottomLeft: Point2D(200, 700),
      );
      final mapper = CourtMapper(corners);
      final tracker = PlayerTracker(courtMapper: mapper, fps: 30.0);

      // 场外观众应被过滤
      final spectator = makePose(20, 400);
      final upper = makePose(500, 220);
      final lower = makePose(500, 580);
      final filtered = tracker.filterOnCourtPoses([spectator, upper, lower]);
      expect(filtered.length, 2);

      // 连续 15 帧移动并统计速度
      for (var f = 1; f <= 15; f++) {
        final uPose = makePose(500 + f * 3.0, 220);
        final lPose = makePose(500 - f * 2.0, 580);
        tracker.update(
          frameIndex: f,
          detectFrameCount: f,
          onCourtPoses: [uPose, lPose],
          ballImagePosition: Point2D(500, 300 + f.toDouble()),
          rallyId: 1,
        );
      }

      final stats = tracker.computeMovementStats(rallyCount: 1);
      expect(stats.upper.matchDistance, greaterThan(0.2));
      expect(stats.upper.currentSpeed, lessThanOrEqualTo(CourtConstants.maxHumanSpeed));
      expect(stats.lower.matchDistance, greaterThan(0.1));
    });

    test('RallyDetector state machine and offline segmentation work accurately', () {
      final detector = RallyDetector();

      // 4 帧球场视图尚未启动回合
      for (var i = 0; i < 4; i++) {
        final step = detector.step(overrideMatchScore: 0.9);
        expect(step.rallyActive, isFalse);
      }
      // 第 5 帧启动第 1 回合
      final startStep = detector.step(overrideMatchScore: 0.9);
      expect(startStep.rallyActive, isTrue);
      expect(startStep.rallyStarted, isTrue);
      expect(startStep.rallyCount, 1);

      // 连续 5 帧非球场视图结束回合
      for (var i = 0; i < 4; i++) {
        expect(detector.step(overrideMatchScore: 0.2).rallyEnded, isFalse);
      }
      final endStep = detector.step(overrideMatchScore: 0.2);
      expect(endStep.rallyEnded, isTrue);
      expect(endStep.rallyActive, isFalse);

      // 离线 NCC 模板匹配自相似性 == 1.0
      final dummyBytes = Uint8List.fromList(
        List<int>.generate(64 * 64 * 3, (i) => (i * 17) % 256),
      );
      final img1 = FrameImage(width: 64, height: 64, bytes: dummyBytes);
      detector.setTemplate(img1);
      expect(detector.computeMatchScore(img1), closeTo(1.0, 1e-4));

      // 离线回合切分与 <150 帧短回合过滤
      final records = <DetectionRecord>[];
      // 回合 1: 180 帧（有效）
      for (var f = 1; f <= 180; f++) {
        records.add(DetectionRecord(
          frame: f,
          timeSec: f / 30.0,
          detectFrame: f,
          upperPlayer: PlayerFrameRecord(court: Point2D(2.0 + (f % 10) * 0.1, 3.0)),
          lowerPlayer: PlayerFrameRecord(court: Point2D(3.0, 10.0 + (f % 10) * 0.1)),
        ));
      }
      // 间隔 150 帧后，一个 50 帧短片段（应被过滤）
      for (var f = 331; f <= 380; f++) {
        records.add(DetectionRecord(
          frame: f,
          timeSec: f / 30.0,
          detectFrame: f,
          upperPlayer: const PlayerFrameRecord(court: Point2D(2.5, 3.0)),
          lowerPlayer: const PlayerFrameRecord(court: Point2D(3.0, 10.0)),
        ));
      }
      final segments = RallyDetector.segmentAndSummarizeRallies(records, fps: 30.0);
      expect(segments.length, 1);
      expect(segments.first.rallyId, 1);
      expect(segments.first.frameCount, 180);
    });

    test('DataExporter round-trips Schema 1.0 JSONL accurately', () async {
      final tmp = await Directory.systemTemp.createTemp('gb_export_test_');
      try {
        final path = '${tmp.path}/detections.jsonl';
        final input = [
          const DetectionRecord(
            frame: 10,
            timeSec: 0.333333,
            detectFrame: 1,
            rallyId: 1,
            upperPlayer: PlayerFrameRecord(
              image: Point2D(450, 210),
              court: Point2D(3.05, 2.40),
              speed: 1.85,
              leftHand: Point2D(440, 170),
              rightHand: Point2D(465, 168),
            ),
            lowerPlayer: PlayerFrameRecord(
              image: Point2D(520, 560),
              court: Point2D(3.20, 10.80),
              speed: 2.10,
            ),
            shuttlecockImage: Point2D(480, 310),
          ),
        ];
        await DataExporter.writeDetectionsJsonl(path, input);
        final readBack = await DataExporter.readDetectionsJsonl(path);
        expect(readBack.length, 1);
        expect(readBack.first.schemaVersion, '1.0');
        expect(readBack.first.frame, 10);
        expect(readBack.first.upperPlayer.court, const Point2D(3.05, 2.40));
        expect(readBack.first.shuttlecockImage, const Point2D(480, 310));
      } finally {
        await tmp.delete(recursive: true);
      }
    });
  });
}
