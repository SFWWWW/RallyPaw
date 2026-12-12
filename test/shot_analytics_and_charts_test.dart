import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:good_badminton_app/core/i18n/app_strings.dart';
import 'package:good_badminton_app/data/visualization/chart_png_exporter.dart';
import 'package:good_badminton_app/domain/algorithms/court_mapper.dart';
import 'package:good_badminton_app/domain/algorithms/shot_analytics_engine.dart';
import 'package:good_badminton_app/domain/models/court_models.dart';
import 'package:good_badminton_app/domain/models/detection_record.dart';
import 'package:good_badminton_app/domain/models/point2d.dart';
import 'package:good_badminton_app/presentation/widgets/tactical_charts_widget.dart';

/// 构造模拟多回合羽毛球往返击球与落点序列（30fps）。
List<DetectionRecord> _buildSyntheticRallyRecords(CourtMapper mapper) {
  const fps = 30.0;
  final records = <DetectionRecord>[];
  var frame = 0;

  void addShotSegment({
    required int rallyId,
    required Point2D fromCourt,
    required Point2D toCourt,
    required Point2D upperCourt,
    required Point2D lowerCourt,
    required int steps,
  }) {
    final uImg = mapper.courtToImage(upperCourt);
    final lImg = mapper.courtToImage(lowerCourt);
    for (var s = 0; s < steps; s++) {
      frame++;
      final t = steps > 1 ? s / (steps - 1) : 1.0;
      final bx = fromCourt.x + (toCourt.x - fromCourt.x) * t;
      final by = fromCourt.y + (toCourt.y - fromCourt.y) * t;
      // 在图像平面略微叠加向上弧线模拟飞行高度
      final ballImgBase = mapper.courtToImage(Point2D(bx, by));
      final arcLift = 32.0 * (4.0 * t * (1.0 - t));
      final ballImg = Point2D(ballImgBase.x, ballImgBase.y - arcLift);

      records.add(DetectionRecord(
        frame: frame,
        timeSec: frame / fps,
        detectFrame: frame,
        rallyId: rallyId,
        upperPlayer: PlayerFrameRecord(
          image: uImg,
          court: upperCourt,
          leftHand: Point2D(uImg.x - 10, uImg.y - 36),
          rightHand: Point2D(uImg.x + 12, uImg.y - 38),
        ),
        lowerPlayer: PlayerFrameRecord(
          image: lImg,
          court: lowerCourt,
          leftHand: Point2D(lImg.x - 12, lImg.y - 42),
          rightHand: Point2D(lImg.x + 14, lImg.y - 44),
        ),
        shuttlecockImage: ballImg,
      ));
    }
  }

  // 回合 1：下场发球 -> 上场击球回吊 -> 下场杀球落界内
  addShotSegment(
    rallyId: 1,
    fromCourt: const Point2D(3.1, 10.6),
    toCourt: const Point2D(2.2, 2.3),
    upperCourt: const Point2D(2.3, 2.5),
    lowerCourt: const Point2D(3.0, 10.4),
    steps: 18,
  );
  addShotSegment(
    rallyId: 1,
    fromCourt: const Point2D(2.2, 2.3),
    toCourt: const Point2D(4.4, 8.6),
    upperCourt: const Point2D(2.3, 2.5),
    lowerCourt: const Point2D(4.3, 8.7),
    steps: 18,
  );
  addShotSegment(
    rallyId: 1,
    fromCourt: const Point2D(4.4, 8.6),
    toCourt: const Point2D(1.5, 2.1),
    upperCourt: const Point2D(3.2, 3.6),
    lowerCourt: const Point2D(4.3, 8.7),
    steps: 16,
  );

  // 回合 2：上场高远球出底线（界外落点 y = 14.1m > 13.4m）
  frame += 30; // 回合间空隙
  addShotSegment(
    rallyId: 2,
    fromCourt: const Point2D(3.0, 10.0),
    toCourt: const Point2D(2.8, 2.4),
    upperCourt: const Point2D(2.8, 2.6),
    lowerCourt: const Point2D(3.0, 9.8),
    steps: 16,
  );
  addShotSegment(
    rallyId: 2,
    fromCourt: const Point2D(2.8, 2.4),
    toCourt: const Point2D(3.2, 14.1),
    upperCourt: const Point2D(2.8, 2.6),
    lowerCourt: const Point2D(3.1, 10.5),
    steps: 18,
  );

  return records;
}

void main() {
  const corners = CourtCorners(
    topLeft: Point2D(220, 110),
    topRight: Point2D(420, 110),
    bottomRight: Point2D(520, 440),
    bottomLeft: Point2D(120, 440),
  );
  final mapper = CourtMapper(corners);

  group('v1.02 ShotAnalyticsEngine', () {
    test('detects multi-rally hit events, player hit-moment stances, and in/out landings', () {
      final records = _buildSyntheticRallyRecords(mapper);
      final summary = ShotAnalyticsEngine.analyze(
        records: records,
        courtMapper: mapper,
        fps: 30.0,
      );

      // 回合 1 至少检测出上场与下场换边击球，回合 2 检测出上场反击
      expect(summary.totalHits, greaterThanOrEqualTo(3));
      expect(summary.upperHitCount, greaterThanOrEqualTo(1));
      expect(summary.lowerHitCount, greaterThanOrEqualTo(1));

      // 每次击球瞬间均采集到了上/下场球员的球场站位
      for (final hit in summary.hitEvents) {
        expect(hit.upperPlayerCourt, isNotNull);
        expect(hit.lowerPlayerCourt, isNotNull);
        expect(hit.hitCourtPosition.x, inInclusiveRange(-1.0, 7.1));
        expect(hit.hitCourtPosition.y, inInclusiveRange(-1.0, 14.4));
      }

      // 轨迹与落点：包含界内终结落点（回合 1）与界外终结落点（回合 2）
      expect(summary.trajectories, isNotEmpty);
      expect(summary.landingPoints, isNotEmpty);
      expect(summary.inCourtLandingCount, greaterThanOrEqualTo(1));
      expect(summary.outCourtLandingCount, greaterThanOrEqualTo(1));

      // 回合筛选准确拆分
      final r1 = summary.filterByRally(1);
      final r2 = summary.filterByRally(2);
      expect(r1.hitEvents.every((e) => e.rallyId == 1), isTrue);
      expect(r2.hitEvents.every((e) => e.rallyId == 2), isTrue);
      expect(r2.outCourtLandingCount, greaterThanOrEqualTo(1));
    });

    test('remains robust under Turbo Mode 2x frameStride (15fps sampling)', () {
      final fullRecords = _buildSyntheticRallyRecords(mapper);
      final strided = [
        for (var i = 0; i < fullRecords.length; i += 2) fullRecords[i],
      ];

      final summary = ShotAnalyticsEngine.analyze(
        records: strided,
        courtMapper: mapper,
        fps: 15.0,
      );

      expect(summary.totalHits, greaterThanOrEqualTo(2));
      expect(summary.landingPoints, isNotEmpty);
      expect(summary.trajectories, isNotEmpty);
    });
  });

  group('v1.02 Tactical 300 DPI PNG Export & Interactive Widgets', () {
    test('exports all three tactical charts to valid PNG files', () async {
      final records = _buildSyntheticRallyRecords(mapper);
      final summary = ShotAnalyticsEngine.analyze(
        records: records,
        courtMapper: mapper,
        fps: 30.0,
      );

      final tmp = await Directory.systemTemp.createTemp('gb_v102_charts_');
      try {
        final fLanding = await ChartPngExporter.exportShuttleLandingPng(
          outputPath: '${tmp.path}/landing.png',
          analytics: summary,
          width: 320,
          height: 580,
        );
        final fHits = await ChartPngExporter.exportHitPointsPng(
          outputPath: '${tmp.path}/hits.png',
          analytics: summary,
          width: 320,
          height: 580,
        );
        final fPos = await ChartPngExporter.exportPlayerHitPositionsPng(
          outputPath: '${tmp.path}/hit_positions.png',
          analytics: summary,
          width: 320,
          height: 580,
        );

        for (final f in [fLanding, fHits, fPos]) {
          expect(f.existsSync(), isTrue);
          expect(f.lengthSync(), greaterThan(1000));
        }
      } finally {
        await tmp.delete(recursive: true);
      }
    });

    testWidgets('renders all three TacticalCourtChartWidget modes cleanly', (tester) async {
      final records = _buildSyntheticRallyRecords(mapper);
      final summary = ShotAnalyticsEngine.analyze(
        records: records,
        courtMapper: mapper,
        fps: 30.0,
      );
      final strings = AppStrings(AppLanguage.zh);

      for (final type in TacticalChartType.values) {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            home: Scaffold(
              body: TacticalCourtChartWidget(
                type: type,
                analytics: summary,
                strings: strings,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(TacticalCourtChartWidget), findsOneWidget);
        expect(find.byType(InteractiveViewer), findsOneWidget);
      }
    });
  });
}
