import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/screens/source_workspace.dart';
import 'package:mediahub_app/widgets/feed_view.dart';
import 'package:mediahub_app/services/ui_layout.dart';
import 'package:mediahub_app/widgets/media_card.dart';

http.Response _json(Object? body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    UiLayout.resetForTest();
  });

  testWidgets('v5.1 底栏合并：推荐/列表 + 源 actions 同一玻璃条、同层级均分', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final client = MockClient((req) async {
      if (req.url.path == '/api/s/list') {
        return _json({
          'items': [
            {'id': '1', 'title': '视频A', 'src': 'tx'},
          ],
          'has_more': false,
        });
      }
      return _json({});
    });
    final tx = sources.firstWhere((s) => s.key == 'tx');
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      final rec = find.byKey(const ValueKey('source-bottom-tab-rec'));
      final list = find.byKey(const ValueKey('source-bottom-tab-list'));
      expect(rec, findsOneWidget);
      expect(list, findsOneWidget);
      expect(find.text('收藏'), findsOneWidget);
      expect(find.text('我的'), findsOneWidget);
      expect(find.text('筛选'), findsNothing, reason: '筛选 actions 已过滤');

      final r0 = tester.getRect(find.descendant(of: rec, matching: find.text('推荐')));
      final r1 = tester.getRect(find.descendant(of: list, matching: find.text('列表')));
      final r2 = tester.getRect(find.text('收藏'));
      final r3 = tester.getRect(find.text('我的'));
      expect((r0.center.dy - r1.center.dy).abs(), lessThan(1), reason: '同一行');
      expect((r0.center.dy - r2.center.dy).abs(), lessThan(1), reason: 'actions 同层级');
      expect((r0.center.dy - r3.center.dy).abs(), lessThan(1));
      final w0 = tester.getRect(rec).width;
      final w1 = tester.getRect(list).width;
      expect(w0, closeTo(w1, 1), reason: 'Expanded 均分');
      expect(w0, closeTo((375 - 24 - 16) / 4, 2));
      expect(tester.takeException(), isNull, reason: '4 项不溢出');
    }, () => client);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('v5.1 单源推荐 tab 改为嵌入整屏 DyFeedPage（无 GridView/返回按钮）', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final kinds = <String>[];
    final client = MockClient((req) async {
      if (req.url.path == '/api/s/list') {
        kinds.add(req.url.queryParameters['kind'] ?? '');
        return _json({
          'items': [
            {'id': '1', 'title': '推荐视频A', 'src': 'tx'},
          ],
          'has_more': false,
        });
      }
      if (req.url.path == '/api/s/detail') return _json({'id': '1', 'title': '推荐视频A', 'playable': false});
      return _json({});
    });
    final tx = sources.firstWhere((s) => s.key == 'tx');
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(kinds.first, 'rec');
      expect(find.byType(FeedView), findsOneWidget);
      expect(find.byType(GridView), findsNothing, reason: '推荐 tab 不再渲染 GridView');
      expect(find.byType(MediaCard), findsNothing);
      expect(find.byIcon(Icons.arrow_back_ios_new_rounded), findsNothing, reason: '嵌入态隐藏返回按钮');
      expect(find.text('推荐视频A'), findsOneWidget);
    }, () => client);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('v5.1 本地短片：tabs 收口 推荐/全部、分类条共用、父子选中态高亮不丢、无「当前：」文字', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final queries = <Map<String, String>>[];
    final client = MockClient((req) async {
      if (req.url.path == '/api/ls/dirs') {
        return _json([
          {
            'cat': 'av/国产',
            'n': 5,
            'name': '国产',
            'kids': [
              {'cat': 'av/国产/自拍', 'n': 2, 'name': '自拍', 'kids': const []},
            ],
          },
          {'cat': 'av/日本', 'n': 3, 'name': '日本', 'kids': const []},
        ]);
      }
      if (req.url.path == '/api/ls/list') {
        queries.add(Map<String, String>.from(req.url.queryParameters));
        return _json({'items': const []});
      }
      if (req.url.path == '/api/nav/config') {
        return _json({'ok': true, 'config': {'cats': {'local': {'order': ['日本', '国产'], 'hidden': []}}}});
      }
      return _json({});
    });
    final local = sources.firstWhere((s) => s.key == 'local');
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: local, onOpenSwitcher: () {})));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      expect(local.tabs.map((t) => t.key).toList(), ['rec', 'all'], reason: '本地不再保留无效的最近入库 tab');
      expect(find.text('最近入库'), findsNothing);
      expect(find.textContaining('当前：'), findsNothing, reason: '删除本地「当前：…」文字');
      expect(queries.first['p'], '1', reason: '推荐 tab 用 p=1');
      // 推荐模式不显示分类条
      expect(find.byKey(const ValueKey('local-cat-av/国产')), findsNothing, reason: '推荐模式隐藏分类条');

      // 切「全部」→ 不带 p，列表模式显示分类条
      await tester.tap(find.byKey(const ValueKey('source-bottom-tab-list')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(queries.last['p'], isNull, reason: '全部 tab 不带 p');
      expect(queries.last['cat'], '');
      // nav cats 顺序：日本排在国产前
      final dirTexts = tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).whereType<String>().toList();
      expect(dirTexts.indexOf('日本 3'), lessThan(dirTexts.indexOf('国产 5')));

      // 选一级目录 → p=1 并出现二级目录行
      await tester.tap(find.byKey(const ValueKey('local-cat-av/国产')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(queries.last['cat'], 'av/国产');
      expect(queries.last['p'], '1');
      expect(find.byKey(const ValueKey('local-kid-av/国产/自拍')), findsOneWidget);

      // 选二级目录 → 精确 cat、不带 p；父分组仍高亮、二级行仍在
      await tester.tap(find.byKey(const ValueKey('local-kid-av/国产/自拍')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(queries.last['cat'], 'av/国产/自拍');
      expect(queries.last['p'], isNull);
      expect(find.byKey(const ValueKey('local-kid-av/国产/自拍')), findsOneWidget, reason: '二级行不消失');
      final parentText = tester.widget<Text>(find.descendant(
        of: find.byKey(const ValueKey('local-cat-av/国产')),
        matching: find.text('国产 5'),
      ));
      expect(parentText.style?.color, Colors.white, reason: '父分组高亮不丢');
      final childText = tester.widget<Text>(find.descendant(
        of: find.byKey(const ValueKey('local-kid-av/国产/自拍')),
        matching: find.text('自拍 2'),
      ));
      expect(childText.style?.color, Colors.white, reason: '子目录选中态可见');
    }, () => client);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
