import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:good_badminton_app/core/i18n/app_strings.dart';
import 'package:good_badminton_app/data/visualization/chart_png_exporter.dart';
import 'package:good_badminton_app/domain/algorithms/court_mapper.dart';
import 'package:good_badminton_app/domain/algorithms/online_shot_speed_estimator.dart';
import 'package:good_badminton_app/domain/algorithms/shot_analytics_engine.dart';
import 'package:good_badminton_app/domain/models/analysis_config.dart';
import 'package:good_badminton_app/domain/models/court_models.dart';
import 'package:good_badminton_app/domain/models/detection_record.dart';
import 'package:good_badminton_app/domain/models/frame_data.dart';
import 'package:good_badminton_app/domain/models/point2d.dart';
import 'package:good_badminton_app/domain/models/shot_analytics.dart';
import 'package:good_badminton_app/pipeline/pipeline_state.dart';
import 'package:good_badminton_app/presentation/providers/app_providers.dart';
import 'package:good_badminton_app/presentation/screens/court_annotation_screen.dart';
import 'package:good_badminton_app/presentation/screens/result_viewer_screen.dart';
import 'package:good_badminton_app/presentation/widgets/tactical_comparison_cards.dart';

void main() {
  const corners = CourtCorners(
    topLeft: Point2D(220, 110),
    topRight: Point2D(420, 110),
    bottomRight: Point2D(520, 440),
    bottomLeft: Point2D(120, 440),
  );
  final mapper = CourtMapper(corners);

  group('v1.04 Aerodynamic Launch Speed Physics', () {
    test('inverts quadratic drag accurately for smash, drop, and deep clear', () {
      // 1. 8.0m 重杀在 0.31s 内到达 -> 气动反演离拍初速应明显高于全程均速 (~95 km/h)，落在 230~290 km/h
      final smashSpeed = ShotAnalyticsEngine.estimateShotSpeed(
        courtDistanceM: 8.0,
        flightDurationSec: 0.31,
        arcRatio: 0.03,
        shotType: ShotType.smash,
        isTerminal: false,
      );
      expect(smashSpeed.launchKmh, isNotNull);
      expect(smashSpeed.avgFlightKmh, isNotNull);
      expect(smashSpeed.launchKmh!, inInclusiveRange(220.0, 295.0));
      expect(smashSpeed.avgFlightKmh!, inInclusiveRange(88.0, 110.0));
      expect(smashSpeed.launchKmh!, greaterThan(smashSpeed.avgFlightKmh! * 2.0));

      // 2. 慢速网前放网 / 吊球应明显低于杀球
      final dropSpeed = ShotAnalyticsEngine.estimateShotSpeed(
        courtDistanceM: 4.5,
        flightDurationSec: 0.78,
        arcRatio: 0.12,
        shotType: ShotType.drop,
      );
      expect(dropSpeed.launchKmh, isNotNull);
      expect(dropSpeed.launchKmh!, inInclusiveRange(35.0, 130.0));
      expect(dropSpeed.launchKmh!, lessThan(smashSpeed.launchKmh!));

      // 3. 超长高远球应有衰减长度修正与上限保护，不出现指数爆炸
      final deepClear = ShotAnalyticsEngine.estimateShotSpeed(
        courtDistanceM: 12.2,
        flightDurationSec: 1.35,
        arcRatio: 0.25,
        shotType: ShotType.clear,
      );
      expect(deepClear.launchKmh, isNotNull);
      expect(deepClear.launchKmh!, lessThanOrEqualTo(320.0));

      // 4. 极短噪点段应返回 null
      final invalid = ShotAnalyticsEngine.estimateShotSpeed(
        courtDistanceM: 1.0,
        flightDurationSec: 0.08,
        arcRatio: 0.01,
        shotType: ShotType.netShot,
      );
      expect(invalid.launchKmh, isNull);
    });
  });

  group('v1.04 End-to-End Speed Analytics, Online Video Speed Box & PNG Export', () {
    List<DetectionRecord> buildFastSmashAndClearRally() {
      const fps = 30.0;
      final records = <DetectionRecord>[];
      var frame = 0;

      void addShot(
        Point2D fromC,
        Point2D toC, {
        required int steps,
        required double arcPx,
      }) {
        final uImg = mapper.courtToImage(const Point2D(3.0, 2.2));
        final lImg = mapper.courtToImage(const Point2D(3.0, 10.8));
        for (var s = 0; s < steps; s++) {
          frame++;
          final t = steps > 1 ? s / (steps - 1) : 1.0;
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
              court: const Point2D(3.0, 2.2),
              leftHand: Point2D(uImg.x - 10, uImg.y - 36),
              rightHand: Point2D(uImg.x + 10, uImg.y - 38),
            ),
            lowerPlayer: PlayerFrameRecord(
              image: lImg,
              court: const Point2D(3.0, 10.8),
              leftHand: Point2D(lImg.x - 12, lImg.y - 46),
              rightHand: Point2D(lImg.x + 12, lImg.y - 48),
            ),
            shuttlecockImage: Point2D(base.x, base.y - arcPx * 4 * t * (1 - t)),
          ));
        }
      }

      // 下场慢速发网前小球 (24 帧 ~0.8s)
      addShot(const Point2D(3.0, 10.5), const Point2D(3.1, 2.3), steps: 24, arcPx: 50);
      // 上场挑高远回下场后场 (36 帧 ~1.2s)
      addShot(const Point2D(3.1, 2.3), const Point2D(3.0, 11.2), steps: 36, arcPx: 110);
      // 下场快速重杀 (10 帧 ~0.33s)
      addShot(const Point2D(3.0, 11.2), const Point2D(2.8, 3.0), steps: 10, arcPx: 8);
      return records;
    }

    test('ShotAnalyticsEngine populates launch speed, peaks, averages by shot type & Top 5', () async {
      final records = buildFastSmashAndClearRally();
      final summary = ShotAnalyticsEngine.analyze(
        records: records,
        courtMapper: mapper,
        fps: 30.0,
      );

      expect(summary.trajectories, isNotEmpty);
      final withSpeed = summary.trajectories
          .where((t) => t.estimatedLaunchSpeedKmh != null)
          .toList();
      expect(withSpeed, isNotEmpty);
      expect(
        summary.upperMetrics.peakLaunchSpeedKmh +
            summary.lowerMetrics.peakLaunchSpeedKmh,
        greaterThan(50.0),
      );

      // fastestShots 按降序排列
      final top = summary.fastestShots;
      expect(top, isNotEmpty);
      for (var i = 1; i < top.length; i++) {
        expect(top[i - 1].launchSpeedKmh, greaterThanOrEqualTo(top[i].launchSpeedKmh));
      }

      // PNG 走势图导出验证
      final tmp = await Directory.systemTemp.createTemp('gb_v104_speed_');
      try {
        final png = await ChartPngExporter.exportShuttleSpeedPng(
          outputPath: '${tmp.path}/speed_profile.png',
          analytics: summary,
          width: 800,
          height: 500,
        );
        expect(png.existsSync(), isTrue);
        expect(png.lengthSync(), greaterThan(1000));
      } finally {
        await tmp.delete(recursive: true);
      }
    });

    test('OnlineShotSpeedEstimator updates after hits, holds between hits, and resets per rally', () {
      final estimator = OnlineShotSpeedEstimator(courtMapper: mapper);
      expect(estimator.current.launchSpeedKmh, isNull);

      final records = buildFastSmashAndClearRally();
      final observedUpdates = <double>[];
      var lastHitCount = 0;

      for (final rec in records) {
        final snap = estimator.update(
          frameIndex: rec.frame,
          timeSec: rec.timeSec!,
          ballImage: rec.shuttlecockImage,
          upperFoot: rec.upperPlayer.image,
          lowerFoot: rec.lowerPlayer.image,
        );
        if (snap.hitCount > lastHitCount && snap.launchSpeedKmh != null) {
          observedUpdates.add(snap.launchSpeedKmh!);
          lastHitCount = snap.hitCount;
        }
        // 一旦检测出首拍后，后续未击球帧保持非空显示，不会闪烁归零
        if (lastHitCount > 0) {
          expect(snap.launchSpeedKmh, isNotNull);
        }
      }

      expect(observedUpdates.length, greaterThanOrEqualTo(2));

      // 回合结束重置后清空球速框
      estimator.resetRally();
      expect(estimator.current.launchSpeedKmh, isNull);
      expect(estimator.current.hitCount, 0);
    });

    test('ShotAnalyticsSummary.activeSpeedSegmentAtFrame stays consistent across hits and rally boundaries', () {
      const s1 = ShuttleTrajectorySegment(
        startFrame: 12,
        endFrame: 35,
        rallyId: 1,
        hitter: PlayerSide.lower,
        shotType: ShotType.serveShort,
        estimatedLaunchSpeedKmh: 76.4,
        courtPoints: [Point2D(3.0, 10.0), Point2D(3.1, 3.0)],
      );
      const s2 = ShuttleTrajectorySegment(
        startFrame: 36,
        endFrame: 50,
        rallyId: 1,
        hitter: PlayerSide.upper,
        shotType: ShotType.smash,
        estimatedLaunchSpeedKmh: 254.2,
        courtPoints: [Point2D(3.1, 3.0), Point2D(2.8, 10.5)],
      );
      const s3Rally2 = ShuttleTrajectorySegment(
        startFrame: 92,
        endFrame: 120,
        rallyId: 2,
        hitter: PlayerSide.upper,
        shotType: ShotType.serveDeep,
        estimatedLaunchSpeedKmh: 162.8,
        courtPoints: [Point2D(3.1, 2.2), Point2D(3.0, 11.4)],
      );
      final summary = ShotAnalyticsSummary.fromParts(
        hitEvents: const [],
        landingPoints: const [],
        trajectories: const [s1, s2, s3Rally2],
        movementSamples: const [],
      );

      // 首拍发球前返回 null
      expect(summary.activeSpeedSegmentAtFrame(5, rallyId: 1), isNull);
      // 击球帧立即切换，并在拍间保持
      expect(
        summary.activeSpeedSegmentAtFrame(12, rallyId: 1)?.estimatedLaunchSpeedKmh,
        76.4,
      );
      expect(
        summary.activeSpeedSegmentAtFrame(25, rallyId: 1)?.estimatedLaunchSpeedKmh,
        76.4,
      );
      expect(
        summary.activeSpeedSegmentAtFrame(36, rallyId: 1)?.estimatedLaunchSpeedKmh,
        254.2,
      );
      // 进入第 2 回合尚未发球前重置为 null，直到帧 92
      expect(summary.activeSpeedSegmentAtFrame(80, rallyId: 2), isNull);
      expect(
        summary.activeSpeedSegmentAtFrame(92, rallyId: 2)?.estimatedLaunchSpeedKmh,
        162.8,
      );
    });

    test('OnlineShotSpeedEstimator rejects tiny depth-axis jitter and never emits bogus 30 km/h', () {
      final estimator = OnlineShotSpeedEstimator(courtMapper: mapper);
      final uImg = mapper.courtToImage(const Point2D(3.0, 2.2));
      final lImg = mapper.courtToImage(const Point2D(3.0, 10.8));

      // 先喂一拍正常高速平抽，让 estimator 记录真实有效读数
      for (var f = 1; f <= 8; f++) {
        final t = (f - 1) / 7.0;
        final pos = mapper.courtToImage(Point2D(3.0, 10.5 - 7.5 * t));
        estimator.update(
          frameIndex: f,
          timeSec: f / 30.0,
          ballImage: pos,
          upperFoot: uImg,
          lowerFoot: lImg,
        );
      }
      final validSpeed = estimator.current.launchSpeedKmh;
      expect(validSpeed, isNotNull);
      expect(validSpeed!, greaterThanOrEqualTo(45.0));

      // 随后喂一段纵深微弱抖动/折返帧（2 帧位移极小），不应覆盖成 30 km/h 伪读数
      final jitterPts = [
        Point2D(uImg.x, uImg.y - 20),
        Point2D(uImg.x + 1, uImg.y - 22),
        Point2D(uImg.x + 2, uImg.y - 23),
        Point2D(uImg.x + 1, uImg.y - 21),
        Point2D(uImg.x, uImg.y - 19),
        Point2D(uImg.x - 1, uImg.y - 20),
      ];
      for (var i = 0; i < jitterPts.length; i++) {
        final snap = estimator.update(
          frameIndex: 20 + i,
          timeSec: (20 + i) / 30.0,
          ballImage: jitterPts[i],
          upperFoot: uImg,
          lowerFoot: lImg,
        );
        if (snap.launchSpeedKmh != null) {
          expect(snap.launchSpeedKmh!, greaterThanOrEqualTo(45.0));
          expect(snap.launchSpeedKmh!, isNot(equals(30.0)));
        }
      }
    });

    testWidgets('renders v1.04 speed comparison card & config toggle cleanly in zh/en/ja', (tester) async {
      const cfg = AnalysisConfig();
      expect(cfg.showShotSpeedBox, isTrue);
      expect(cfg.copyWith(showShotSpeedBox: false).showShotSpeedBox, isFalse);

      final records = buildFastSmashAndClearRally();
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
        expect(find.text(strings.t('v104_speed_title')), findsOneWidget);
        expect(find.text(strings.t('v104_speed_timeline')), findsOneWidget);
        expect(find.text(strings.t('v104_all_shots_speed')), findsOneWidget);
        expect(find.textContaining(strings.t('v104_filter_all')), findsOneWidget);
      }
    });

    test('ShotAnalyticsEngine recovers missed opposite return shot between same-side hits & disconnected segment starter', () {
      const fps = 30.0;
      final records = <DetectionRecord>[];
      var frame = 0;

      void pushTrajectory({
        required Point2D fromC,
        required Point2D toC,
        required int steps,
        required double arcPx,
        bool putUpperNear = false,
      }) {
        final uImg = mapper.courtToImage(const Point2D(3.0, 2.2));
        final lImg = mapper.courtToImage(const Point2D(3.0, 10.8));
        for (var s = 0; s < steps; s++) {
          frame++;
          final t = steps > 1 ? s / (steps - 1) : 1.0;
          final bx = fromC.x + (toC.x - fromC.x) * t;
          final by = fromC.y + (toC.y - fromC.y) * t;
          final base = mapper.courtToImage(Point2D(bx, by));
          records.add(DetectionRecord(
            frame: frame,
            timeSec: frame / fps,
            detectFrame: frame,
            rallyId: 1,
            upperPlayer: PlayerFrameRecord(
              image: putUpperNear ? mapper.courtToImage(Point2D(bx, by)) : uImg,
              court: const Point2D(3.0, 2.2),
            ),
            lowerPlayer: PlayerFrameRecord(
              image: lImg,
              court: const Point2D(3.0, 10.8),
            ),
            shuttlecockImage: Point2D(base.x, base.y - arcPx * 4 * t * (1 - t)),
          ));
        }
      }

      // 第1拍：下场发球 (frame 1..18)
      pushTrajectory(fromC: const Point2D(3.0, 10.2), toC: const Point2D(3.0, 2.5), steps: 18, arcPx: 50);
      // 第2拍：上场接球打回下场后场，但故意让速度曲线极其平缓/缺少手腕靠近，模拟中间一拍漏检 (frame 19..38)
      pushTrajectory(fromC: const Point2D(3.0, 2.5), toC: const Point2D(2.9, 11.0), steps: 20, arcPx: 45);
      // 第3拍：下场直接再次加速反击 (frame 39..52)
      pushTrajectory(fromC: const Point2D(2.9, 11.0), toC: const Point2D(3.2, 3.0), steps: 14, arcPx: 10);

      // 断轨 1.2s 后，重连片段入段首拍（1.4m 网前扑球，测试短距网前拍也不再漏检）
      frame += 36;
      pushTrajectory(fromC: const Point2D(3.2, 4.5), toC: const Point2D(2.8, 7.6), steps: 10, arcPx: 6);
      pushTrajectory(fromC: const Point2D(2.8, 7.6), toC: const Point2D(3.1, 6.2), steps: 6, arcPx: 4);

      final summary = ShotAnalyticsEngine.analyze(
        records: records,
        courtMapper: mapper,
        fps: fps,
      );
      expect(summary.trajectories.length, greaterThanOrEqualTo(4));
      final shortSpeed = ShotAnalyticsEngine.estimateShotSpeed(
        courtDistanceM: 1.4,
        flightDurationSec: 0.16,
        arcRatio: 0.02,
        shotType: ShotType.netShot,
      );
      expect(shortSpeed.launchKmh, isNotNull);
    });

    testWidgets('CourtAnnotationScreen opens bottom arrow nudge pad on corner double-tap and commits with Done', (tester) async {
      final blankPng = img.encodePng(img.Image(width: 8, height: 6));
      final fakeFrame = FrameImage(
        width: 640,
        height: 480,
        bytes: Uint8List(640 * 480 * 3),
        format: FramePixelFormat.rgb888,
      );
      final draft = WorkflowDraft(
        templateFrame: fakeFrame,
        templatePreviewBytes: blankPng,
        courtAnnotation: CourtAnnotation(
          corners: corners,
          roi: CourtMapper.computeExpandedRoi(corners, 640, 480),
          midHeight: 275,
          imageWidth: 640,
          imageHeight: 480,
        ),
      );

      final strings = AppStrings(AppLanguage.zh);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            workflowDraftProvider.overrideWith((ref) => draft),
          ],
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: const CourtAnnotationScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 找到画布渲染区域并换算第一个角点 (220, 110) 在屏幕上的位置执行双击
      final canvasFinder = find.descendant(
        of: find.byType(InteractiveViewer),
        matching: find.byType(GestureDetector),
      ).first;
      final topLeft = tester.getTopLeft(canvasFinder);
      final size = tester.getSize(canvasFinder);
      final corner1Screen = Offset(
        topLeft.dx + (220.0 / 640.0) * size.width,
        topLeft.dy + (110.0 / 480.0) * size.height,
      );

      await tester.tapAt(corner1Screen);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(corner1Screen);
      await tester.pumpAndSettle();

      // 弹出底部微调面板，展示角点 #1 坐标 (220, 110)
      expect(find.textContaining('${strings.t('corner_nudge_title')} #1 (220, 110)'), findsOneWidget);

      // 点击「右」箭头移动 +1px -> (221, 110)
      await tester.tap(find.byIcon(Icons.keyboard_arrow_right));
      await tester.pumpAndSettle();
      expect(find.textContaining('#1 (221, 110)'), findsOneWidget);

      // 点击「确定」按钮收起微调面板，恢复底部确认按钮
      await tester.tap(find.text(strings.t('corner_nudge_done')));
      await tester.pumpAndSettle();
      expect(find.text(strings.t('apply_corners')), findsOneWidget);
    });

    testWidgets('TacticalComparisonDashboard collapses sections by default and expands/switches sub-tabs on tap', (tester) async {
      final records = buildFastSmashAndClearRally();
      final summary = ShotAnalyticsEngine.analyze(
        records: records,
        courtMapper: mapper,
        fps: 30.0,
      );
      final strings = AppStrings(AppLanguage.zh);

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

      // 默认仅展开球速对比，「单拍累计路径距离」等明细节处于折叠收起状态
      expect(find.text(strings.t('v104_speed_timeline')), findsOneWidget);
      expect(find.text(strings.t('v103_path_per_shot')), findsNothing);

      // 向下滚动直至「平均击球移动距离对比」小 Tab 进入视口后点击展开
      await tester.scrollUntilVisible(
        find.text(strings.t('v103_avg_dist_title')),
        200.0,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.t('v103_avg_dist_title')));
      await tester.pumpAndSettle();
      expect(find.text(strings.t('v103_path_per_shot')), findsOneWidget);

      // 在球速卡片内部向上滚动找到并点击「Top 5 榜」分段小 Tab，切换到 Top 5 排行榜
      await tester.scrollUntilVisible(
        find.text(strings.t('stats_tab_top5')),
        -200.0,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.t('stats_tab_top5')));
      await tester.pumpAndSettle();
      expect(find.text(strings.t('v104_top5_fastest')), findsOneWidget);
      expect(find.text(strings.t('v104_speed_timeline')), findsNothing);
    });

    testWidgets('ResultViewerScreen Canvas Inspector plays/pauses, cycles playback speed and jumps to shot', (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 932));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final records = buildFastSmashAndClearRally();
      final summary = ShotAnalyticsEngine.analyze(
        records: records,
        courtMapper: mapper,
        fps: 30.0,
      );
      final fakeResult = PipelineRunResult(
        outputDir: '.',
        detectionsPath: 'detections.jsonl',
        metadataPath: 'metadata.json',
        records: records,
        rallies: const [],
        finalStats: MatchMovementSnapshot.empty,
        courtAnnotation: CourtAnnotation(
          corners: corners,
          roi: CourtMapper.computeExpandedRoi(corners, 640, 480),
          midHeight: 275,
          imageWidth: 640,
          imageHeight: 480,
        ),
        durationSec: records.length / 30.0,
        processingSec: 1.0,
        shotAnalytics: summary,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeResultProvider.overrideWith((ref) => fakeResult),
          ],
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: const ResultViewerScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 初始停在第 1 帧，点击播放按钮启动逐帧回放
      expect(find.textContaining('Frame 1 '), findsOneWidget);
      await tester.tap(find.byIcon(Icons.play_arrow));
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.byIcon(Icons.pause), findsOneWidget);
      expect(find.textContaining('Frame 1 '), findsNothing);

      // 点击暂停按钮停下
      await tester.tap(find.byIcon(Icons.pause));
      await tester.pump();
      expect(find.byIcon(Icons.play_arrow), findsOneWidget);

      // 倍速切换：1.0x -> 0.5x -> 0.25x
      expect(find.text('1.0x'), findsOneWidget);
      await tester.tap(find.text('1.0x'));
      await tester.pump();
      expect(find.text('0.5x'), findsOneWidget);
      await tester.tap(find.text('0.5x'));
      await tester.pump();
      expect(find.text('0.25x'), findsOneWidget);

      // 若有识别拍段，验证按拍快速定位可用
      if (summary.trajectories.length >= 2) {
        final strings = AppStrings(AppLanguage.zh);
        final secondChipLabel =
            '${strings.t('inspector_shot_prefix')}2${strings.t('inspector_shot_suffix')}';
        final secondFinder = find.textContaining(secondChipLabel);
        if (secondFinder.evaluate().isNotEmpty) {
          await tester.ensureVisible(secondFinder.first);
          await tester.tap(secondFinder.first);
          await tester.pump();
          expect(
            find.textContaining('Frame ${summary.trajectories[1].startFrame} '),
            findsOneWidget,
          );
        }
      }
    });
  });
}
