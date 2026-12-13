import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:good_badminton_app/core/constants/court_constants.dart';
import 'package:good_badminton_app/core/i18n/app_strings.dart';
import 'package:good_badminton_app/data/visualization/chart_png_exporter.dart';
import 'package:good_badminton_app/domain/algorithms/court_mapper.dart';
import 'package:good_badminton_app/domain/algorithms/monotrack_3d_solver.dart';
import 'package:good_badminton_app/domain/algorithms/shot_analytics_engine.dart';
import 'package:good_badminton_app/domain/algorithms/stroke_biomechanics_analyzer.dart';
import 'package:good_badminton_app/domain/models/court_models.dart';
import 'package:good_badminton_app/domain/models/detection_record.dart';
import 'package:good_badminton_app/domain/models/point2d.dart';
import 'package:good_badminton_app/domain/models/pose_models.dart';
import 'package:good_badminton_app/domain/models/shot_analytics.dart';
import 'package:good_badminton_app/presentation/widgets/tactical_comparison_cards.dart';

void main() {
  const symmetricCorners = CourtCorners(
    topLeft: Point2D(220, 110),
    topRight: Point2D(420, 110),
    bottomRight: Point2D(520, 440),
    bottomLeft: Point2D(120, 440),
  );
  const obliqueCorners = CourtCorners(
    topLeft: Point2D(190, 115),
    topRight: Point2D(395, 102),
    bottomRight: Point2D(545, 430),
    bottomLeft: Point2D(135, 452),
  );

  group('v1.05 MonoTrack 3D Camera & RK4 Physics Solver', () {
    test('MonocularCourtCamera calibrates from corners and projects z>0 above ground', () {
      for (final corners in [symmetricCorners, obliqueCorners]) {
        final mapper = CourtMapper(corners);
        final cam = MonocularCourtCamera.fromCourtMapper(
          mapper,
          imageWidth: 640,
          imageHeight: 480,
        );
        expect(cam.focalLengthPx, inInclusiveRange(250.0, 1800.0));

        // 地面 4 角点 z=0 重投影误差应极低
        final groundPts = [
          (0.0, 0.0, corners.topLeft),
          (CourtConstants.courtWidth, 0.0, corners.topRight),
          (CourtConstants.courtWidth, CourtConstants.courtLength, corners.bottomRight),
          (0.0, CourtConstants.courtLength, corners.bottomLeft),
        ];
        for (final (cx, cy, imgPt) in groundPts) {
          final proj = cam.project(cx, cy, 0.0);
          expect(proj, isNotNull);
          expect(proj!.distanceTo(imgPt), lessThan(2.5));
        }

        // 网心上方 z=2.0m 投影画面纵坐标应严格小于地面点 z=0（图像 Y 向上变小）
        final p0 = cam.project(3.05, 6.7, 0.0);
        final p2 = cam.project(3.05, 6.7, 2.0);
        expect(p0, isNotNull);
        expect(p2, isNotNull);
        expect(p2!.y, lessThan(p0!.y));
      }
    });

    test('MonoTrack3DSolver reconstructs 3D clear and smash elevation, net clearance & speed', () {
      final mapper = CourtMapper(symmetricCorners);
      final cam = MonocularCourtCamera.fromCourtMapper(
        mapper,
        imageWidth: 640,
        imageHeight: 480,
      );

      // 合成真实物理高远球：下场 (3.0, 11.4, 2.15) 以向上仰角击至上场后场
      final times = List<double>.generate(28, (i) => i / 30.0);
      final gtClear = MonoTrack3DSolver.integrateRk4(
        x0: 3.0,
        y0: 11.4,
        z0: 2.15,
        vx0: 0.1,
        vy0: -26.0,
        vz0: 15.0,
        dragLengthM: 4.8,
        sampleTimesSec: times,
      );
      final obs = <({double timeSec, Point2D image})>[];
      for (final p3 in gtClear) {
        final px = cam.project(p3.x, p3.y, p3.z);
        if (px != null) obs.add((timeSec: p3.timeSec, image: px));
      }
      final solved = MonoTrack3DSolver.solveShot(
        camera: cam,
        observations: obs,
        startCourt: Point2D(gtClear.first.x, gtClear.first.y),
        endCourt: Point2D(gtClear.last.x, gtClear.last.y),
        shotType: ShotType.clear,
      );

      expect(solved, isNotNull);
      expect(solved!.points3D.length, greaterThanOrEqualTo(4));
      expect(solved.apexHeightM, greaterThan(3.0));
      expect(solved.netClearanceM, isNotNull);
      expect(solved.netClearanceM!, greaterThan(0.3));
      expect(solved.launchElevationDeg, greaterThan(10.0));
      expect(solved.reprojectionErrorPx, lessThan(18.0));
      expect(solved.launchSpeed3DKmh, inInclusiveRange(70.0, 240.0));
    });
  });

  group('v1.05 SmashMaster AI Offline Stroke Biomechanics', () {
    PlayerPose makePose({
      required double shoulderX,
      required double shoulderY,
      required double elbowX,
      required double elbowY,
      required double wristX,
      required double wristY,
      required double prevWristX,
      required double prevWristY,
    }) {
      final kps = List<Keypoint>.filled(
        17,
        const Keypoint(x: 0, y: 0, score: 0),
      );
      kps[0] = Keypoint(x: shoulderX - 6, y: shoulderY - 22, score: 0.95); // nose
      kps[5] = Keypoint(x: shoulderX - 18, y: shoulderY, score: 0.95); // l_shoulder
      kps[6] = Keypoint(x: shoulderX, y: shoulderY, score: 0.95); // r_shoulder
      kps[8] = Keypoint(x: elbowX, y: elbowY, score: 0.95); // r_elbow
      kps[10] = Keypoint(x: wristX, y: wristY, score: 0.95); // r_wrist
      kps[15] = Keypoint(x: shoulderX - 14, y: shoulderY + 86, score: 0.95); // l_ankle
      kps[16] = Keypoint(x: shoulderX + 4, y: shoulderY + 86, score: 0.95); // r_ankle
      // 在左腕处设置较远位置，使右手判定为主拍手
      kps[9] = Keypoint(x: prevWristX, y: prevWristY, score: 0.90);
      return PlayerPose(keypoints: kps, score: 0.95);
    }

    test('distinguishes high extended smash form from tucked-elbow low contact & outputs tips', () {
      const hitGood = HitEvent(
        frame: 20,
        timeSec: 20 / 30.0,
        rallyId: 1,
        hitter: PlayerSide.lower,
        ballImage: Point2D(322, 232),
        hitCourtPosition: Point2D(3.1, 10.5),
      );
      const hitPoor = HitEvent(
        frame: 40,
        timeSec: 40 / 30.0,
        rallyId: 1,
        hitter: PlayerSide.upper,
        ballImage: Point2D(300, 128),
        hitCourtPosition: Point2D(3.0, 2.8),
      );
      final trajs = [
        const ShuttleTrajectorySegment(
          startFrame: 20,
          endFrame: 32,
          rallyId: 1,
          hitter: PlayerSide.lower,
          shotType: ShotType.smash,
          courtPoints: [Point2D(3.1, 10.5), Point2D(3.0, 3.0)],
        ),
        const ShuttleTrajectorySegment(
          startFrame: 40,
          endFrame: 56,
          rallyId: 1,
          hitter: PlayerSide.upper,
          shotType: ShotType.clear,
          courtPoints: [Point2D(3.0, 2.8), Point2D(3.1, 11.2)],
        ),
      ];

      final posesByFrame = <int, List<PlayerPose>>{};
      // 下场高点充分伸臂扣杀（肩 320,300 -> 肘 321,265 -> 腕 322,232，约 178° 伸展）
      for (var f = 15; f <= 21; f++) {
        final t = (f - 15) / 6.0;
        final wx = 310.0 + 12.0 * t;
        final wy = 285.0 - 53.0 * math.sin(t * math.pi * 0.5);
        posesByFrame[f] = [
          makePose(
            shoulderX: 320,
            shoulderY: 300,
            elbowX: 321,
            elbowY: 265,
            wristX: wx,
            wristY: wy,
            prevWristX: 292,
            prevWristY: 315,
          ),
        ];
      }
      // 上场夹臂低点击高远球（肩 300,130 -> 肘 318,148 -> 腕 298,132，约 90° 夹肘 & 腕未过肩）
      for (var f = 35; f <= 41; f++) {
        posesByFrame[f] = [
          makePose(
            shoulderX: 300,
            shoulderY: 130,
            elbowX: 322,
            elbowY: 148,
            wristX: 298,
            wristY: 146,
            prevWristX: 270,
            prevWristY: 165,
          ),
        ];
      }

      final records = <DetectionRecord>[
        DetectionRecord(
          frame: 20,
          timeSec: 20 / 30.0,
          detectFrame: 20,
          upperPlayer: PlayerFrameRecord.empty,
          lowerPlayer: const PlayerFrameRecord(image: Point2D(312, 396)),
        ),
        DetectionRecord(
          frame: 40,
          timeSec: 40 / 30.0,
          detectFrame: 40,
          upperPlayer: const PlayerFrameRecord(image: Point2D(292, 226)),
          lowerPlayer: PlayerFrameRecord.empty,
        ),
      ];

      final samples = StrokeBiomechanicsAnalyzer.analyzeAll(
        hitEvents: const [hitGood, hitPoor],
        trajectories: trajs,
        records: records,
        posesByFrame: posesByFrame,
        fps: 30.0,
      );

      expect(samples.length, 2);
      final good = samples.firstWhere((s) => s.hitter == PlayerSide.lower);
      final poor = samples.firstWhere((s) => s.hitter == PlayerSide.upper);
      expect(good.elbowExtensionDeg, greaterThan(155.0));
      expect(poor.elbowExtensionDeg, lessThan(130.0));
      expect(good.overallScore, greaterThan(poor.overallScore));
      expect(poor.tips, contains(BiomechanicsTipCode.extendElbowMore));
    });
  });

  group('v1.05 End-to-End 3D Chart Export & UI Accordion Tabs', () {
    test('ShotAnalyticsEngine produces 3D profile, PNG export, and UI tabs expand in zh/en/ja', () async {
      final mapper = CourtMapper(symmetricCorners);
      const fps = 30.0;
      final records = <DetectionRecord>[];
      var frame = 0;

      void addShot(Point2D fromC, Point2D toC, int steps, double arcPx) {
        final uImg = mapper.courtToImage(const Point2D(3.0, 2.2));
        final lImg = mapper.courtToImage(const Point2D(3.0, 10.8));
        for (var s = 0; s < steps; s++) {
          frame++;
          final t = steps > 1 ? s / (steps - 1) : 1.0;
          final base = mapper.courtToImage(Point2D(
            fromC.x + (toC.x - fromC.x) * t,
            fromC.y + (toC.y - fromC.y) * t,
          ));
          records.add(DetectionRecord(
            frame: frame,
            timeSec: frame / fps,
            detectFrame: frame,
            rallyId: 1,
            upperPlayer: PlayerFrameRecord(
              image: uImg,
              court: const Point2D(3.0, 2.2),
              rightHand: Point2D(uImg.x + 8, uImg.y - 40),
            ),
            lowerPlayer: PlayerFrameRecord(
              image: lImg,
              court: const Point2D(3.0, 10.8),
              rightHand: Point2D(lImg.x + 10, lImg.y - 68),
            ),
            shuttlecockImage: Point2D(base.x, base.y - arcPx * 4 * t * (1 - t)),
          ));
        }
      }

      addShot(const Point2D(3.0, 10.6), const Point2D(3.1, 2.2), 26, 95);
      addShot(const Point2D(3.1, 2.2), const Point2D(2.8, 11.0), 12, 14);

      final summary = ShotAnalyticsEngine.analyze(
        records: records,
        courtMapper: mapper,
        fps: fps,
        imageWidth: 640,
        imageHeight: 480,
      );

      expect(
        summary.trajectories.where((t) => t.trajectory3D != null),
        isNotEmpty,
      );
      expect(summary.biomechanicsSamples, isNotEmpty);

      final tmp = await Directory.systemTemp.createTemp('gb_v105_3d_');
      try {
        final png = await ChartPngExporter.exportSideElevation3DPng(
          outputPath: '${tmp.path}/shuttle_3d_elevation.png',
          analytics: summary,
          width: 900,
          height: 500,
        );
        expect(png.existsSync(), isTrue);
        expect(png.lengthSync(), greaterThan(1000));
      } finally {
        await tmp.delete(recursive: true);
      }
    });

    testWidgets('TacticalComparisonDashboard shows v1.05 3D & biomechanics tabs and expands on tap', (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 932));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final mapper = CourtMapper(symmetricCorners);
      const fps = 30.0;
      final records = <DetectionRecord>[];
      final uImg = mapper.courtToImage(const Point2D(3.0, 2.2));
      final lImg = mapper.courtToImage(const Point2D(3.0, 10.8));
      for (var i = 1; i <= 24; i++) {
        final t = (i - 1) / 23.0;
        final base = mapper.courtToImage(Point2D(3.0, 10.5 - 8.2 * t));
        records.add(DetectionRecord(
          frame: i,
          timeSec: i / fps,
          detectFrame: i,
          rallyId: 1,
          upperPlayer: PlayerFrameRecord(
            image: uImg,
            court: const Point2D(3.0, 2.2),
            rightHand: Point2D(uImg.x + 8, uImg.y - 38),
          ),
          lowerPlayer: PlayerFrameRecord(
            image: lImg,
            court: const Point2D(3.0, 10.8),
            rightHand: Point2D(lImg.x + 10, lImg.y - 68),
          ),
          shuttlecockImage: Point2D(base.x, base.y - 80.0 * 4 * t * (1 - t)),
        ));
      }
      final summary = ShotAnalyticsEngine.analyze(
        records: records,
        courtMapper: mapper,
        fps: fps,
        imageWidth: 640,
        imageHeight: 480,
      );

      for (final lang in AppLanguage.values) {
        final strings = AppStrings(lang);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            home: Scaffold(
              body: ListView(
                children: [
                  TacticalComparisonDashboard(
                    analytics: summary,
                    strings: strings,
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(strings.t('v105_3d_title')), findsOneWidget);
        expect(find.text(strings.t('v105_bio_title')), findsOneWidget);
      }

      final zhStrings = AppStrings(AppLanguage.zh);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: ListView(
              children: [
                TacticalComparisonDashboard(
                  analytics: summary,
                  strings: zhStrings,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text(zhStrings.t('v105_3d_title')),
        180.0,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(zhStrings.t('v105_3d_title')));
      await tester.pumpAndSettle();
      expect(find.text(zhStrings.t('v105_3d_side_view')), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text(zhStrings.t('v105_bio_title')),
        180.0,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(zhStrings.t('v105_bio_title')));
      await tester.pumpAndSettle();
      expect(find.text(zhStrings.t('v105_bio_advice')), findsOneWidget);
    });
  });
}
