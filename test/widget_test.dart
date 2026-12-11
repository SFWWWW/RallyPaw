import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:good_badminton_app/core/i18n/app_strings.dart';
import 'package:good_badminton_app/domain/interfaces/media_and_history.dart';
import 'package:good_badminton_app/domain/models/analysis_history.dart';
import 'package:good_badminton_app/main.dart';
import 'package:good_badminton_app/presentation/providers/app_providers.dart';

class _InMemoryHistoryRepo implements HistoryRepository {
  final List<AnalysisHistoryItem> _items = [];
  @override
  Future<void> clearAll() async => _items.clear();
  @override
  Future<void> deleteById(String id) async =>
      _items.removeWhere((e) => e.id == id);
  @override
  Future<List<AnalysisHistoryItem>> getAll() async => List.of(_items);
  @override
  Future<void> upsert(AnalysisHistoryItem item) async {
    _items.removeWhere((e) => e.id == item.id);
    _items.insert(0, item);
  }
}

void main() {
  testWidgets('GoodBadmintonApp renders home, switches language, and navigates',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          historyRepoProvider.overrideWithValue(_InMemoryHistoryRepo()),
        ],
        child: const GoodBadmintonApp(),
      ),
    );
    await tester.pumpAndSettle();

    // 默认中文首页，品牌名统一为 RallyPaw
    expect(find.text('RallyPaw'), findsOneWidget);
    expect(find.text('开始视频分析'), findsWidgets);

    // 跳转到设置页并测试运行时切换到 English
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    expect(find.text('设置与模型管理'), findsOneWidget);

    await tester.tap(find.text(AppLanguage.en.displayName));
    await tester.pumpAndSettle();
    expect(find.text('Settings & Models'), findsOneWidget);
  });
}
