import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/screens/agg_list_page.dart';
import 'package:mediahub_app/services/ui_layout.dart';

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

  MockClient buildClient(List<Map<String, String>> filterCalls) => MockClient((req) async {
        if (req.url.path == '/api/agg/filters') {
          return _json({
            'sources': [
              {
                'src': 'tx',
                'name': '糖心',
                'tabs': [
                  {'key': 'tag1', 'label': '人妻'},
                ],
              },
              {
                'src': 'hg',
                'name': '黄果',
                'tabs': [
                  {'key': 'hot', 'label': '热播'},
                ],
              },
            ],
          });
        }
        if (req.url.path == '/api/agg/list') {
          filterCalls.add({'f': (req.url.queryParametersAll['f'] ?? const []).join(',')});
          return _json({
            'items': [
              {'id': '1', 'title': '糖心视频', 'src': 'tx'},
              {'id': '2', 'title': '黄果视频', 'src': 'hg'},
            ],
            'has_more': false,
          });
        }
        return _json({});
      });

  testWidgets('v5.1 选单源：面板只列该源分类、其它源筛选被移除并写回、请求只带该源条件；切回全部不恢复', (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      'mh_agg_filter_videos': ['tx:tag1', 'hg:hot'],
    });
    final calls = <Map<String, String>>[];
    final client = buildClient(calls);
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: AggListPage(kind: 'videos')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('糖心 · 人妻'), findsNothing, reason: 'v5.7 主页不再展示已选条件 chips');
      expect(find.text('黄果 · 热播'), findsNothing);
      expect(find.byKey(const ValueKey('agg-filter-badge')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('agg-filter-badge')), matching: find.text('2')), findsOneWidget);
      expect(find.text('筛选（2）'), findsNothing, reason: '筛选按钮改为纯图标不带文字');
      expect(find.text('筛选'), findsNothing);
      expect(calls.last['f'], 'tx:tag1,hg:hot');

      // 选中具体源「糖心」
      await tester.tap(find.text('糖心'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byKey(const ValueKey('agg-filter-badge')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('agg-filter-badge')), matching: find.text('1')), findsOneWidget);
      expect(calls.last['f'], 'tx:tag1', reason: 'aggList 只带当前源条件');
      final sp = await SharedPreferences.getInstance();
      expect(sp.getStringList('mh_agg_filter_videos'), ['tx:tag1'], reason: '其它源条件已移除并写回');

      // 打开筛选面板：只列糖心，搜索也搜不出黄果
      await tester.tap(find.byKey(const ValueKey('agg-filter-btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('agg-filter-row-tx')), findsOneWidget);
      expect(find.byKey(const ValueKey('agg-filter-row-hg')), findsNothing, reason: '单源面板不列其它源');
      await tester.enterText(find.byType(TextField), '黄果');
      await tester.pump();
      expect(find.byKey(const ValueKey('agg-filter-row-hg')), findsNothing, reason: '搜索也不能搜出别的源');
      await tester.tap(find.text('关闭'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      // 切回全部来源：不自动恢复已移除的黄果筛选
      await tester.tap(find.text('全部来源'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byKey(const ValueKey('agg-filter-badge')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('agg-filter-badge')), matching: find.text('1')), findsOneWidget);
      expect((await SharedPreferences.getInstance()).getStringList('mh_agg_filter_videos'), ['tx:tag1']);
      expect(calls.last['f'], 'tx:tag1');
    }, () => client);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('v5.1 全部来源：面板列全部源的分类筛选', (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final calls = <Map<String, String>>[];
    final client = buildClient(calls);
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: AggListPage(kind: 'videos')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(find.byKey(const ValueKey('agg-filter-btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('agg-filter-row-tx')), findsOneWidget);
      expect(find.byKey(const ValueKey('agg-filter-row-hg')), findsOneWidget);
      // 搜索过滤仍正常
      await tester.enterText(find.byType(TextField), '黄果');
      await tester.pump();
      expect(find.byKey(const ValueKey('agg-filter-row-hg')), findsOneWidget);
      expect(find.byKey(const ValueKey('agg-filter-row-tx')), findsNothing);
    }, () => client);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
