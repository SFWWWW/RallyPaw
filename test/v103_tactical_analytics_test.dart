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
import 'package:good_badminton_app/domain/models/shot_analytics.dart';
import 'package:good_badminton_app/presentation/widgets/tactical_charts_widget.dart';
import 'package:good_badminton_app/presentation/widgets/tactical_comparison_cards.dart';

/// 构造不对称控场模拟回合：下场球员稳守中路（每拍移动 < 1m），上场球员被调动满场奔跑（每拍移动 3~4m）。
List<DetectionRecord> _buildAsymmetricControlRally(CourtMapper mapper) {
  const fps = 30.0;
  final records = <DetectionRecord>[];
  var frame = 0;

  void addExchange({
    required int rallyId,
    required Point2D ballFrom,
    required Point2D ballTo,
    required Point2D upperStart,
    required Point2D upperEnd,
    required Point2D lowerStart,
    required Point2D lowerEnd,
    required int steps,
    double arcPx = 30.0,
  }) {
    for (var s = 0; s < steps; s++) {
      frame++;
      final t = steps > 1 ? s / (steps - 1) : 1.0;
      final bx = ballFrom.x + (ballTo.x - ballFrom.x) * t;
      final by = ballFrom.y + (ballTo.y - ballFrom.y) * t;
      final bBase = mapper.courtToImage(Point2D(bx, by));
      final ballImg = Point2D(bBase.x, bBase.y - arcPx * (4 * t * (1 - t)));

      final uCourt = Point2D(
        upperStart.x + (upperEnd.x - upperStart.x) * t,
        upperStart.y + (upperEnd.y - upperStart.y) * t,
      );
      final lCourt = Point2D(
        lowerStart.x + (lowerEnd.x - lowerStart.x) * t,
        lowerStart.y + (lowerEnd.y - lowerStart.y) * t,
      );
      final uImg = mapper.courtToImage(uCourt);
      final lImg = mapper.courtToImage(lCourt);

      records.add(DetectionRecord(
        frame: frame,
        timeSec: frame / fps,
        detectFrame: frame,
        rallyId: rallyId,
        upperPlayer: PlayerFrameRecord(
          image: uImg,
          court: uCourt,
          leftHand: Point2D(uImg.x - 10, uImg.y - 36),
          rightHand: Point2D(uImg.x + 10, uImg.y - 38),
        ),
        lowerPlayer: PlayerFrameRecord(
          image: lImg,
          court: lCourt,
          leftHand: Point2D(lImg.x - 12, lImg.y - 42),
          rightHand: Point2D(lImg.x + 12, lImg.y - 44),
        ),
        shuttlecockImage: ballImg,
      ));
    }
  }

  // 第 1 拍：下场发内角小球到 1 号区 -> 上场从后场冲到前场接球（过网后自然下落）
  addExchange(
    rallyId: 1,
    ballFrom: const Point2D(3.0, 9.2),
    ballTo: const Point2D(3.1, 4.4),
    upperStart: const Point2D(3.0, 2.2),
    upperEnd: const Point2D(3.1, 4.4),
    lowerStart: const Point2D(3.0, 9.4),
    lowerEnd: const Point2D(3.0, 9.6),
    steps: 20,
    arcPx: 55.0,
  );
  // 第 2 拍：上场挑后场 -> 下场仅微调 0.6m 到位
  addExchange(
    rallyId: 1,
    ballFrom: const Point2D(3.1, 4.4),
    ballTo: const Point2D(3.3, 10.2),
    upperStart: const Point2D(3.1, 4.4),
    upperEnd: const Point2D(2.6, 3.0),
    lowerStart: const Point2D(3.0, 9.6),
    lowerEnd: const Point2D(3.3, 10.1),
    steps: 28,
    arcPx: 75.0,
  );
  // 第 3 拍：下场斜线高远压上场右后场底角 -> 上场长距离斜线奔跑 4m+
  addExchange(
    rallyId: 1,
    ballFrom: const Point2D(3.3, 10.2),
    ballTo: const Point2D(5.4, 1.3),
    upperStart: const Point2D(2.6, 3.0),
    upperEnd: const Point2D(5.3, 1.5),
    lowerStart: const Point2D(3.3, 10.1),
    lowerEnd: const Point2D(3.0, 9.7),
    steps: 28,
    arcPx: 95.0,
  );
  // 第 4 拍：上场勉强回中路 -> 下场顺势直线重杀至上场左前中区终结
  addExchange(
    rallyId: 1,
    ballFrom: const Point2D(5.4, 1.3),
    ballTo: const Point2D(2.8, 9.8),
    upperStart: const Point2D(5.3, 1.5),
    upperEnd: const Point2D(3.5, 2.8),
    lowerStart: const Point2D(3.0, 9.7),
    lowerEnd: const Point2D(2.8, 9.8),
    steps: 24,
    arcPx: 45.0,
  );
  addExchange(
    rallyId: 1,
    ballFrom: const Point2D(2.8, 9.8),
    ballTo: const Point2D(1.1, 3.2),
    upperStart: const Point2D(3.5, 2.8),
    upperEnd: const Point2D(1.6, 3.4),
    lowerStart: const Point2D(2.8, 9.8),
    lowerEnd: const Point2D(3.0, 9.6),
    steps: 14,
    arcPx: 8.0,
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

  group('v1.03 LandingZoneStats (9-Grid & Out Breakdown)', () {
    test('computes uniform 9-grid entropy=1.0, concentrated=0.0, and out-of-bounds breakdown', () {
      LandingPoint makeLp(double x, double y) => LandingPoint(
            frame: 1,
            timeSec: 0.1,
            courtPosition: Point2D(x, y),
            imagePosition: const Point2D(0, 0),
            targetHalf: y < 6.7 ? PlayerSide.upper : PlayerSide.lower,
            inDoublesCourt: x >= 0 && x <= 6.10 && y >= 0 && y <= 13.40,
            inSinglesCourt: x >= 0.46 && x <= 5.64 && y >= 0 && y <= 13.40,
            isTerminalLanding: true,
          );

      // 均匀分布于下半场 9 个格子
      final xs = [1.0, 3.05, 5.1];
      final ys = [7.8, 10.0, 12.5];
      final uniform = [
        for (final y in ys)
          for (final x in xs) makeLp(x, y),
      ];
      final statsUniform = LandingZoneStats.fromLandings(uniform);
      expect(statsUniform.inCourtCount, 9);
      expect(statsUniform.spreadEntropy, closeTo(1.0, 1e-3));
      expect(statsUniform.frontRatio, closeTo(1 / 3, 1e-6));
      expect(statsUniform.midRatio, closeTo(1 / 3, 1e-6));
      expect(statsUniform.backRatio, closeTo(1 / 3, 1e-6));

      // 全部集中在同一格 + 3 个不同方向出界
      final concentrated = [
        makeLp(1.0, 7.8),
        makeLp(1.1, 7.9),
        makeLp(3.0, 14.0), // 出底线
        makeLp(-0.3, 9.0), // 出左边线
        makeLp(6.5, 9.0), // 出右边线
      ];
      final statsConc = LandingZoneStats.fromLandings(concentrated);
      expect(statsConc.inCourtCount, 2);
      expect(statsConc.spreadEntropy, closeTo(0.0, 1e-6));
      expect(statsConc.outBackCount, 1);
      expect(statsConc.outLeftCount, 1);
      expect(statsConc.outRightCount, 1);
    });
  });

  group('v1.03 Shot Classification & Serve 1-5 Zones', () {
    test('classifies all 5 badminton serve target zones accurately', () {
      expect(ShotAnalyticsEngine.classifyServeZone(const Point2D(3.05, 8.9)), 1);
      expect(ShotAnalyticsEngine.classifyServeZone(const Point2D(4.50, 9.0)), 2);
      expect(ShotAnalyticsEngine.classifyServeZone(const Point2D(5.40, 9.0)), 3);
      expect(ShotAnalyticsEngine.classifyServeZone(const Point2D(5.30, 12.1)), 4);
      expect(ShotAnalyticsEngine.classifyServeZone(const Point2D(3.20, 12.2)), 5);
    });

    test('classifies all 8 shot types and straight vs cross-court accurately', () {
      // 1. 发小球（1号区）
      final serveShort = ShotAnalyticsEngine.classifyShot(
        startCourt: const Point2D(2.6, 8.9),
        endCourt: const Point2D(3.3, 4.4),
        flightDurationSec: 0.65,
        arcRatio: 0.08,
        isFirstShotInRally: true,
      );
      expect(serveShort.type, ShotType.serveShort);
      expect(serveShort.serveZone, 1);

      // 2. 发后场球（4号区）
      final serveDeep = ShotAnalyticsEngine.classifyShot(
        startCourt: const Point2D(2.6, 8.9),
        endCourt: const Point2D(5.3, 1.3),
        flightDurationSec: 1.05,
        arcRatio: 0.22,
        isFirstShotInRally: true,
      );
      expect(serveDeep.type, ShotType.serveDeep);
      expect(serveDeep.serveZone, 4);
      expect(serveDeep.isCrossCourt, isTrue);

      // 3. 杀球
      final smash = ShotAnalyticsEngine.classifyShot(
        startCourt: const Point2D(2.0, 11.4),
        endCourt: const Point2D(2.1, 3.2),
        flightDurationSec: 0.50,
        arcRatio: 0.04,
        isFirstShotInRally: false,
      );
      expect(smash.type, ShotType.smash);
      expect(smash.isCrossCourt, isFalse);

      // 4. 高远球
      final clear = ShotAnalyticsEngine.classifyShot(
        startCourt: const Point2D(1.5, 11.8),
        endCourt: const Point2D(4.8, 1.2),
        flightDurationSec: 1.25,
        arcRatio: 0.26,
        isFirstShotInRally: false,
      );
      expect(clear.type, ShotType.clear);
      expect(clear.isCrossCourt, isTrue);

      // 5. 吊球
      final drop = ShotAnalyticsEngine.classifyShot(
        startCourt: const Point2D(1.8, 11.6),
        endCourt: const Point2D(1.9, 5.1),
        flightDurationSec: 0.92,
        arcRatio: 0.09,
        isFirstShotInRally: false,
      );
      expect(drop.type, ShotType.drop);

      // 6. 平抽挡
      final drive = ShotAnalyticsEngine.classifyShot(
        startCourt: const Point2D(2.0, 9.6),
        endCourt: const Point2D(2.1, 3.3),
        flightDurationSec: 0.46,
        arcRatio: 0.02,
        isFirstShotInRally: false,
      );
      expect(drive.type, ShotType.drive);

      // 7. 挑球
      final lift = ShotAnalyticsEngine.classifyShot(
        startCourt: const Point2D(2.2, 8.1),
        endCourt: const Point2D(2.4, 1.1),
        flightDurationSec: 1.10,
        arcRatio: 0.23,
        isFirstShotInRally: false,
      );
      expect(lift.type, ShotType.lift);

      // 8. 网前球
      final net = ShotAnalyticsEngine.classifyShot(
        startCourt: const Point2D(2.1, 7.9),
        endCourt: const Point2D(2.3, 5.5),
        flightDurationSec: 0.55,
        arcRatio: 0.06,
        isFirstShotInRally: false,
      );
      expect(net.type, ShotType.netShot);
    });
  });

  group('v1.03 Movement Distance, Efficiency, PNG Export & UI Dashboard', () {
    test('quantifies asymmetric movement distance and higher efficiency for controlling player', () async {
      final records = _buildAsymmetricControlRally(mapper);
      final summary = ShotAnalyticsEngine.analyze(
        records: records,
        courtMapper: mapper,
        fps: 30.0,
      );

      expect(summary.totalHits, greaterThanOrEqualTo(4));
      expect(summary.trajectories, isNotEmpty);
      expect(summary.upperMetrics.shotCount, greaterThanOrEqualTo(1));
      expect(summary.lowerMetrics.shotCount, greaterThanOrEqualTo(1));

      // 上场球员被满场调动，平均每拍移动距离应显著大于稳守中路的下场球员
      expect(
        summary.upperMetrics.avgPathDistancePerShot,
        greaterThan(summary.lowerMetrics.avgPathDistancePerShot),
      );
      // 下场球员以更小跑动换取更大调动，调动杠杆比与综合效率应更高
      expect(
        summary.lowerMetrics.displacementLeverage,
        greaterThan(summary.upperMetrics.displacementLeverage),
      );
      expect(
        summary.lowerMetrics.efficiencyScore,
        greaterThan(summary.upperMetrics.efficiencyScore),
      );
      expect(summary.lowerMetrics.efficiencyScore, inInclusiveRange(0, 100));
      expect(summary.upperMetrics.efficiencyScore, inInclusiveRange(0, 100));

      // 首拍发球应被识别并归类至 1~5 号区
      expect(
        summary.lowerMetrics.totalServes + summary.upperMetrics.totalServes,
        greaterThanOrEqualTo(1),
      );
      // 物理对称约束：单回合内上下场球种总数差值不得超过 1
      expect(
        (summary.upperMetrics.totalClassifiedShots -
                summary.lowerMetrics.totalClassifiedShots)
            .abs(),
        lessThanOrEqualTo(1),
      );

      // 300 DPI 九宫格 PNG 导出验证
      final tmp = await Directory.systemTemp.createTemp('gb_v103_grid_');
      try {
        final fGrid = await ChartPngExporter.exportLandingZonesPng(
          outputPath: '${tmp.path}/landing_zones.png',
          analytics: summary,
          width: 320,
          height: 580,
        );
        expect(fGrid.existsSync(), isTrue);
        expect(fGrid.lengthSync(), greaterThan(1000));
      } finally {
        await tmp.delete(recursive: true);
      }
    });

    test('enforces strict side alternation and avoids upper-player bias on high-arc clears and dropouts', () {
      const fps = 30.0;
      final records = <DetectionRecord>[];
      var frame = 0;

      // 模拟 1 回合 4 次高弧线往返（弧高高达 130px，画面最高点紧贴上场球员）
      // 以及 1 段短暂空中残段（不跨网，不应被误判为上场球）
      void addHighClear(Point2D fromC, Point2D toC, {double arcPx = 130.0, int steps = 26}) {
        final uImg = mapper.courtToImage(const Point2D(3.0, 2.0));
        final lImg = mapper.courtToImage(const Point2D(3.0, 11.2));
        for (var s = 0; s < steps; s++) {
          frame++;
          final t = s / (steps - 1);
          final bx = fromC.x + (toC.x - fromC.x) * t;
          final by = fromC.y + (toC.y - fromC.y) * t;
          final base = mapper.courtToImage(Point2D(bx, by));
          records.add(DetectionRecord(
            frame: frame,
            timeSec: frame / fps,
            detectFrame: frame,
            rallyId: 1,
            upperPlayer: PlayerFrameRecord(
              image: uImg,
              court: const Point2D(3.0, 2.0),
              leftHand: Point2D(uImg.x - 8, uImg.y - 30),
              rightHand: Point2D(uImg.x + 8, uImg.y - 32),
            ),
            lowerPlayer: PlayerFrameRecord(
              image: lImg,
              court: const Point2D(3.0, 11.2),
              leftHand: Point2D(lImg.x - 14, lImg.y - 58),
              rightHand: Point2D(lImg.x + 14, lImg.y - 60),
            ),
            shuttlecockImage: Point2D(base.x, base.y - arcPx * 4 * t * (1 - t)),
          ));
        }
      }

      addHighClear(const Point2D(3.0, 11.2), const Point2D(3.0, 2.0));
      addHighClear(const Point2D(3.0, 2.0), const Point2D(3.0, 11.2));
      addHighClear(const Point2D(3.0, 11.2), const Point2D(3.0, 2.0));
      addHighClear(const Point2D(3.0, 2.0), const Point2D(3.0, 11.2));

      // 插入一段空中短噪点残段（丢球 0.9s 后在画面上方短暂出现 5 帧，未跨网）
      frame += 27;
      for (var s = 0; s < 5; s++) {
        frame++;
        records.add(DetectionRecord(
          frame: frame,
          timeSec: frame / fps,
          detectFrame: frame,
          rallyId: 1,
          upperPlayer: const PlayerFrameRecord(
            image: Point2D(320, 160),
            court: Point2D(3.0, 2.0),
          ),
          lowerPlayer: const PlayerFrameRecord(
            image: Point2D(320, 390),
            court: Point2D(3.0, 11.2),
          ),
          shuttlecockImage: Point2D(320 + s * 2.0, 95.0 - s * 2.0),
        ));
      }

      final summary = ShotAnalyticsEngine.analyze(
        records: records,
        courtMapper: mapper,
        fps: fps,
      );

      // 上下场均应有球种计数，且差值不超过 1（绝不出现上场远大于下场）
      expect(summary.upperMetrics.totalClassifiedShots, greaterThanOrEqualTo(1));
      expect(summary.lowerMetrics.totalClassifiedShots, greaterThanOrEqualTo(1));
      expect(
        (summary.upperMetrics.totalClassifiedShots -
                summary.lowerMetrics.totalClassifiedShots)
            .abs(),
        lessThanOrEqualTo(1),
      );
      // 同一回合只应有最多 1 记发球（不能把断轨重连误算为发球）
      expect(
        summary.upperMetrics.totalServes + summary.lowerMetrics.totalServes,
        lessThanOrEqualTo(1),
      );
      // 同一连续段内不应出现同侧连续击球
      for (var i = 1; i < summary.hitEvents.length; i++) {
        expect(
          summary.hitEvents[i].hitter,
          isNot(summary.hitEvents[i - 1].hitter),
        );
      }
    });

    testWidgets('renders 9-grid overlay toggle and TacticalComparisonDashboard in zh/en/ja', (tester) async {
      final records = _buildAsymmetricControlRally(mapper);
      final summary = ShotAnalyticsEngine.analyze(
        records: records,
        courtMapper: mapper,
        fps: 30.0,
      );

      for (final lang in AppLanguage.values) {
        final strings = AppStrings(lang);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            home: Scaffold(
              body: ListView(
                children: [
                  SizedBox(
                    height: 360,
                    child: TacticalCourtChartWidget(
                      type: TacticalChartType.shuttleLandingTrajectory,
                      analytics: summary,
                      strings: strings,
                    ),
                  ),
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
        expect(find.byType(TacticalComparisonDashboard), findsOneWidget);
        expect(find.text(strings.t('v103_avg_dist_title')), findsOneWidget);
        expect(find.text(strings.t('v103_efficiency_title')), findsOneWidget);
        expect(find.text(strings.t('v103_shot_types_title')), findsOneWidget);
        expect(find.text(strings.t('v103_nine_grid_title')), findsOneWidget);
      }
    });
  });
}
