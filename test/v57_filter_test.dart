import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/screens/agg_list_page.dart';
import 'package:mediahub_app/screens/global_feed_page.dart';
import 'package:mediahub_app/screens/source_workspace.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';
import 'package:mediahub_app/state/privacy.dart';
import 'package:mediahub_app/state/ui_memory.dart';

http.Response _json(Object? body, [int code = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      code,
      headers: {'content-type': 'application/json'},
    );

MhVideoController _fakeCtrl() {
  final c = MhVideoController.networkUrl(Uri.parse('https://cdn.test/v.m3u8'));
  c.value.isInitialized = true;
  c.value.isPlaying = false;
  c.value.duration = const Duration(seconds: 100);
  c.value.position = const Duration(seconds: 10);
  c.value.size = const Size(1280, 720);
  return c;
}

void _setPhone(WidgetTester tester) {
  tester.view.physicalSize = const Size(400, 900);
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
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    UiLayout.resetForTest();
    UiMemory.clearForTest();
    Privacy.enabled.value = false;
    GlobalFeedPage.debugControllerFactory = (_, __) => _fakeCtrl();
    GlobalFeedPage.debugPreloadAlive = 0;
    GlobalFeedPage.debugPreloadPeak = 0;
  });

  tearDown(() {
    GlobalFeedPage.debugControllerFactory = null;
  });

  MockClient aggClient(
    List<List<String>> fCalls, {
    List<String>? rawUrls,
  }) =>
      MockClient((req) async {
        if (req.url.path == '/api/agg/filters') {
          return _json({
            'sources': [
              {
                'src': '98t',
                'name': '98堂',
                'tabs': [
                  {
                    'key': 'bforum',
                    'label': '论坛板块',
                    'cats': [
                      {'id': 'c1', 'name': '原创自拍区'},
                      {'id': 'c2', 'name': '成人文学'},
                    ],
                  },
                ],
              },
            ],
          });
        }
        if (req.url.path == '/api/agg/list') {
          fCalls.add(List<String>.from(req.url.queryParametersAll['f'] ?? const []));
          rawUrls?.add(req.url.toString());
          return _json({
            'items': [
              {'id': '1', 'title': '帖子1', 'src': '98t'},
            ],
            'has_more': false,
          });
        }
        return _json({});
      });

  testWidgets('v5.7 全站筛选：纯图标无文字/无已选 chips 行/旧 src:tab 条件兼容', (tester) async {
    _setPhone(tester);
    SharedPreferences.setMockInitialValues({
      'mh_agg_filter_videos': ['98t:bforum'],
    });
    final calls = <List<String>>[];
    final client = aggClient(calls);
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: AggListPage(kind: 'videos')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final btn = find.byKey(const ValueKey('agg-filter-btn'));
      expect(btn, findsOneWidget);
      expect(tester.getSize(btn), const Size(44, 44));
      expect(find.descendant(of: btn, matching: find.byIcon(Icons.tune_rounded)), findsOneWidget);
      expect(find.text('筛选'), findsNothing, reason: '筛选按钮不能有文字');
      expect(find.textContaining('筛选（'), findsNothing);
      expect(find.byType(ActionChip), findsNothing);
      expect(find.byType(InputChip), findsNothing, reason: '已选条件 chips 行已删除');
      expect(find.textContaining('98堂 · '), findsNothing);

      // 角标显示生效条件数，旧数据 src:tab 仍生效
      expect(find.byKey(const ValueKey('agg-filter-badge')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('agg-filter-badge')), matching: find.text('1')), findsOneWidget);
      expect(calls.last, ['98t:bforum'], reason: '旧数据 src:tab 仍发出');

      // 按钮位于来源行最右侧
      final all = tester.getCenter(find.text('全部来源'));
      expect(tester.getCenter(btn).dx, greaterThan(all.dx + 100), reason: '筛选 icon 固定在来源行右侧');
    }, () => client);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('v5.7 全站筛选面板：支持二级分类多选并集，发出 f=src:tab:cat，清空可用', (tester) async {
    _setPhone(tester);
    final calls = <List<String>>[];
    final rawUrls = <String>[];
    final client = aggClient(calls, rawUrls: rawUrls);
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: AggListPage(kind: 'videos')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const ValueKey('agg-filter-badge')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('agg-filter-btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('agg-filter-row-98t')));
      await tester.pump();
      expect(find.byKey(const ValueKey('agg-filter-cat-98t-bforum-原创自拍区')), findsOneWidget);
      expect(find.byKey(const ValueKey('agg-filter-cat-98t-bforum-成人文学')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('agg-filter-cat-98t-bforum-原创自拍区')));
      await tester.pump();
      expect(find.text('应用（1）'), findsOneWidget);
      await tester.tap(find.text('应用（1）'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(calls.last, ['98t:bforum:原创自拍区']);
      expect(rawUrls.last, contains('f=98t%3Abforum%3A'), reason: 'f 参数 URL 编码');
      final sp = await SharedPreferences.getInstance();
      expect(sp.getStringList('mh_agg_filter_videos'), ['98t:bforum:原创自拍区']);
      expect(find.byKey(const ValueKey('agg-filter-badge')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('agg-filter-badge')), matching: find.text('1')), findsOneWidget);
      expect(find.byType(InputChip), findsNothing, reason: '主页不展示已选条件');

      // 再次打开面板：已选二级分类可恢复，继续多选第二项（并集）
      await tester.tap(find.byKey(const ValueKey('agg-filter-btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // 已有生效筛选时该源默认展开，二级分类直接可见
      final firstChip = tester.widget<FilterChip>(find.byKey(const ValueKey('agg-filter-cat-98t-bforum-原创自拍区')));
      expect(firstChip.selected, isTrue, reason: '已选二级分类恢复选中态');
      await tester.tap(find.byKey(const ValueKey('agg-filter-cat-98t-bforum-成人文学')));
      await tester.pump();
      expect(find.text('应用（2）'), findsOneWidget);
      await tester.tap(find.text('应用（2）'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(calls.last, ['98t:bforum:原创自拍区', '98t:bforum:成人文学']);
      expect((await SharedPreferences.getInstance()).getStringList('mh_agg_filter_videos'),
          ['98t:bforum:原创自拍区', '98t:bforum:成人文学']);

      // 清空：取消全部回到无筛选
      await tester.tap(find.byKey(const ValueKey('agg-filter-btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('清空'));
      await tester.pump();
      expect(find.text('显示全部内容'), findsOneWidget);
      await tester.tap(find.text('显示全部内容'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(calls.last, isEmpty, reason: '清空后不带 f');
      expect((await SharedPreferences.getInstance()).getStringList('mh_agg_filter_videos'), isNull);
      expect(find.byKey(const ValueKey('agg-filter-badge')), findsNothing);
    }, () => client);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('v5.7 单源二级分类多选并集：cats 带全部选中项、id 取第一个、取消全部回无筛选', (tester) async {
    _setPhone(tester);
    final queries = <Map<String, String>>[];
    final client = MockClient((req) async {
      final p = req.url.path;
      if (p == '/api/nav/config') {
        return _json({
          'ok': true,
          'config': {
            'tabs': {
              'tx': ['home', 'rec'],
            },
            'cats': {
              'tx/home': {
                'order': ['分类甲', '分类乙', '分类丙'],
                'hidden': const [],
              },
            },
          },
        });
      }
      if (p == '/api/s/list') {
        final q = Map<String, String>.from(req.url.queryParameters);
        queries.add(q);
        return _json({
          'items': [
            for (var i = 0; i < 30; i++) {'id': 'v$i', 'title': '列表$i', 'src': 'tx', 'cover': ''},
          ],
          'has_more': false,
        });
      }
      if (p == '/api/tx/tags') return _json({'tags': const []});
      if (p == '/api/taste/bans') return _json(const []);
      if (p == '/api/sub/list' || p == '/api/follow/author/list' || p == '/api/s/related') return _json(const []);
      return _json({});
    });
    final tx = sources.firstWhere((s) => s.key == 'tx');
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(find.byKey(const ValueKey('source-bottom-tab-list')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.byKey(const ValueKey('cat-chip-分类甲')), findsOneWidget);
      expect(
        queries.any((q) => q['kind'] == 'home' && !q.containsKey('cats')),
        isTrue,
        reason: '默认列表 tab 请求无筛选（相邻 tab 可预取第1页）',
      );

      // 多选：甲 + 乙，不截断为 1 个
      await tester.tap(find.byKey(const ValueKey('cat-chip-分类甲')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(queries.last['cats'], '分类甲');
      expect(queries.last['id'], '分类甲');
      await tester.tap(find.byKey(const ValueKey('cat-chip-分类乙')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(queries.last['cats'], '分类甲,分类乙', reason: '多选并集全部带 cats');
      expect(queries.last['id'], '分类甲', reason: 'id 保持第一个兼容旧后端');
      expect(find.byKey(const ValueKey('cat-filter-badge')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('cat-filter-badge')), matching: find.text('2')), findsOneWidget);

      // 多选后滚动归零
      await tester.drag(find.byType(GridView), const Offset(0, -400));
      await tester.pump();
      final scrollable = find.descendant(of: find.byType(GridView), matching: find.byType(Scrollable));
      expect(tester.state<ScrollableState>(scrollable).position.pixels, greaterThan(50));
      await tester.tap(find.byKey(const ValueKey('cat-chip-分类丙')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(queries.last['cats'], '分类甲,分类乙,分类丙');
      expect(tester.state<ScrollableState>(scrollable).position.pixels, lessThan(5), reason: '分类切换回顶');

      // 筛选面板恢复多选状态
      await tester.tap(find.byKey(const ValueKey('cat-filter-btn')));
      await tester.pumpAndSettle();
      expect(find.text('应用筛选（已选 3）'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cat-filter-badge')), findsOneWidget);

      // 逐个取消：全部取消后回到无 cats/id 请求
      await tester.tap(find.byKey(const ValueKey('cat-chip-分类甲')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(queries.last['cats'], '分类乙,分类丙');
      await tester.tap(find.byKey(const ValueKey('cat-chip-分类乙')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(queries.last['cats'], '分类丙');
      await tester.tap(find.byKey(const ValueKey('cat-chip-分类丙')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(queries.last.containsKey('cats'), isFalse, reason: '取消全部不发 cats');
      expect(queries.last.containsKey('id'), isFalse);
      expect(find.byKey(const ValueKey('cat-filter-badge')), findsNothing);
    }, () => client);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
