import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/screens/agg_list_page.dart';
import 'package:mediahub_app/screens/source_workspace.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';
import 'package:mediahub_app/widgets/feed_view.dart';
import 'package:mediahub_app/widgets/top_tab_bar.dart';

http.Response _json(Object? body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );

void _setPhone(WidgetTester tester) {
  tester.view.physicalSize = const Size(375, 812);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackSettings.resetForTest();
    RoutePrefs.clearMemoryCache();
    UiLayout.resetForTest();
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    FeedView.debugControllerFactory = null;
    FeedView.debugPreloadAlive = 0;
    FeedView.debugPreloadPeak = 0;
  });

  tearDown(() {
    FeedView.debugControllerFactory = null;
    FeedView.debugPreloadAlive = 0;
    FeedView.debugPreloadPeak = 0;
  });

  testWidgets('v5.12 ⑤ 全站与单源顶部 tab 条共用 TopTabBar，样式参数一致', (tester) async {
    _setPhone(tester);
    final tx = sources.firstWhere((s) => s.key == 'tx');

    final client = MockClient((req) async {
      final p = req.url.path;
      if (p == '/api/s/list') {
        return _json({
          'items': [
            {'id': '1', 'title': '视频A', 'src': 'tx'},
          ],
          'has_more': false,
        });
      }
      if (p == '/api/agg/filters') {
        return _json({
          'sources': [
            {
              'src': 'tx',
              'name': '糖心',
              'tabs': [
                {'key': 'home', 'label': '首页'},
              ],
            },
          ],
        });
      }
      if (p == '/api/agg/list') {
        return _json({
          'items': [
            {'id': '1', 'title': '糖心视频', 'src': 'tx'},
          ],
          'has_more': false,
        });
      }
      if (p == '/api/taste/bans') return _json(const []);
      if (p == '/api/ui/layout') return _json({});
      if (p == '/api/nav/config') return _json({});
      return _json({});
    });

    await http.runWithClient(() async {
      // 单源：切到列表模式显示顶部一级 tab 条
      await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(find.byKey(const ValueKey('source-bottom-tab-list')));
      await tester.pump();
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }

      final singleBarFinder = find.byWidgetPredicate((w) => w is TopTabBar && w.keyPrefix == 'source-top-tab');
      expect(singleBarFinder, findsOneWidget, reason: '单源顶部 tab 使用共享 TopTabBar');
      expect(find.byType(ChoiceChip), findsNothing);
      final singleBar = singleBarFinder;
      final singleBarRect = tester.getRect(singleBar);
      final singleChip = find.byKey(const ValueKey('source-top-tab-home'));
      final singleChipRect = tester.getRect(singleChip);
      final singleSelected = tester.widget<Text>(find.descendant(of: singleChip, matching: find.text('首页')));
      final singleUnselectedChip = find.byKey(const ValueKey('source-top-tab-tag'));
      final singleUnselected = tester.widget<Text>(find.descendant(of: singleUnselectedChip, matching: find.text('标签')));
      final singleChipBox = tester.widget<Container>(find.descendant(of: singleChip, matching: find.byType(Container)).first);
      final singleDeco = singleChipBox.decoration as BoxDecoration;

      // 全站聚合页：顶部来源条
      await tester.pumpWidget(const MaterialApp(home: AggListPage(kind: 'videos')));
      await tester.pump();
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      final aggBarFinder = find.byWidgetPredicate((w) => w is TopTabBar && w.keyPrefix == 'agg-src-tab');
      expect(aggBarFinder, findsOneWidget, reason: '全站来源条使用共享 TopTabBar');
      expect(find.byType(ChoiceChip), findsNothing, reason: '不再手写 ChoiceChip 来源条');
      final aggBarRect = tester.getRect(aggBarFinder);
      final aggChip = find.byKey(const ValueKey('agg-src-tab-__all__'));
      final aggChipRect = tester.getRect(aggChip);
      final aggSelected = tester.widget<Text>(find.descendant(of: aggChip, matching: find.text('全部来源')));
      final aggUnselectedChip = find.byKey(const ValueKey('agg-src-tab-tx'));
      final aggUnselected = tester.widget<Text>(find.descendant(of: aggUnselectedChip, matching: find.text('糖心')));

      // 同一组件类型 + 同一套样式参数（左右 padding / 高度 / chips 高度 / 字号 / 圆角 / 选中态）
      expect(singleBarRect.height, closeTo(TopTabBar.barHeight + TopTabBar.bottomGap, 0.1));
      expect(aggBarRect.height, closeTo(singleBarRect.height, 0.1), reason: '下方空隙一致');
      expect(singleChipRect.height, closeTo(TopTabBar.chipHeight, 0.1));
      expect(aggChipRect.height, closeTo(singleChipRect.height, 0.1), reason: 'chips 高度一致');
      expect(singleChipRect.left - singleBarRect.left, closeTo(16, 0.1), reason: '单源左 padding 16');
      expect(aggChipRect.left - aggBarRect.left, closeTo(singleChipRect.left - singleBarRect.left, 0.1), reason: '全站左 padding 与单源一致');

      expect(singleSelected.style?.fontSize, TopTabBar.chipFontSize);
      expect(aggSelected.style?.fontSize, singleSelected.style?.fontSize, reason: '字号一致');
      expect(singleSelected.style?.fontWeight, FontWeight.w700);
      expect(aggSelected.style?.fontWeight, singleSelected.style?.fontWeight, reason: '选中态字重一致');
      expect(singleSelected.style?.color, Colors.white);
      expect(aggSelected.style?.color, singleSelected.style?.color, reason: '选中态颜色一致');
      expect(singleUnselected.style?.fontSize, aggUnselected.style?.fontSize);
      expect(singleUnselected.style?.fontWeight, aggUnselected.style?.fontWeight, reason: '未选中态一致');
      expect(singleUnselected.style?.color, aggUnselected.style?.color);

      // 圆角一致（chip 容器 999 胶囊）
      final aggChipBox = tester.widget<Container>(find.descendant(of: aggChip, matching: find.byType(Container)).first);
      final aggDeco = aggChipBox.decoration as BoxDecoration;
      expect(singleDeco.borderRadius, BorderRadius.circular(TopTabBar.chipRadius));
      expect(aggDeco.borderRadius, singleDeco.borderRadius, reason: '圆角一致');

      // 筛选 icon 逻辑保留
      expect(find.byKey(const ValueKey('agg-filter-btn')), findsOneWidget);
    }, () => client);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
