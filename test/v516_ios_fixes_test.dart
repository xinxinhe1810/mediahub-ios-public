import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/models/models.dart';
import 'package:mediahub_app/screens/agg_list_page.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/screens/tags_pages.dart';
import 'package:mediahub_app/services/agg_filter_codec.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';
import 'package:mediahub_app/widgets/media_card.dart';
import 'package:mediahub_app/widgets/top_tab_bar.dart';

http.Response _json(Object? body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );

void _setPhone(WidgetTester tester, {Size size = const Size(375, 812)}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _settle(WidgetTester tester, {int rounds = 5}) async {
  await tester.pump();
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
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
    DetailPage.debugWarmHook = null;
  });

  tearDown(() {
    DetailPage.debugWarmHook = null;
  });

  group('v5.16 ① TopTabBar 选中项自动居中', () {
    testWidgets('首次布局与选中项变化后把选中 chip 滚到视口中间；同数据重建不跳动', (tester) async {
      _setPhone(tester);
      List<TopTabItem> build(int sel) => [
            for (var i = 0; i < 12; i++)
              TopTabItem('k$i', '分类$i', selected: i == sel),
          ];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: TopTabBar(keyPrefix: 't', items: build(5), onSelect: (_) {}),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      final barCenter = tester.getCenter(find.byType(TopTabBar)).dx;
      final chip5 = tester.getRect(find.byKey(const ValueKey('t-k5')));
      expect((chip5.center.dx - barCenter).abs(), lessThan(3.0),
          reason: '首次布局后选中 chip 居中');
      final lv = tester.widget<ListView>(find.byType(ListView));
      expect(lv.controller!.offset, greaterThan(0), reason: '列表确实发生了横向滚动');
      expect(tester.getRect(find.byKey(const ValueKey('t-k5'))).center.dx,
          lessThan(tester.getRect(find.byKey(const ValueKey('t-k6'))).center.dx));

      // 选中项变化 -> 动画居中到新 chip
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: TopTabBar(keyPrefix: 't', items: build(8), onSelect: (_) {}),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      final chip8 = tester.getRect(find.byKey(const ValueKey('t-k8')));
      expect((chip8.center.dx - barCenter).abs(), lessThan(3.0),
          reason: '选中 key 变化后重新居中');

      // 相同 items/选中态重建（页面 loading 等 setState）不应把列表滚回，避免频切闪烁
      await tester.drag(find.byType(ListView), const Offset(-30, 0));
      await tester.pump(const Duration(milliseconds: 80));
      final dragged = tester.getRect(find.byKey(const ValueKey('t-k8')));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: TopTabBar(keyPrefix: 't', items: build(8), onSelect: (_) {}),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      if (find.byKey(const ValueKey('t-k8')).evaluate().isNotEmpty) {
        final after = tester.getRect(find.byKey(const ValueKey('t-k8')));
        expect((after.left - dragged.left).abs(), lessThan(1.0),
            reason: '相同选中项重建不重置滚动位置');
      }
    });
  });

  group('v5.16 ② 切源/刷新顶部源 chips 稳定', () {
    testWidgets('列表请求进行中（loading 清空 items）时顶部源 chips 仍保留 catalog 全部源', (tester) async {
      _setPhone(tester);
      final gate = <Completer<http.Response>>[];
      var listCalls = 0;
      final client = MockClient((req) async {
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
          listCalls++;
          if (listCalls == 1) {
            return _json({
              'items': [
                {'id': '1', 'title': '糖心视频', 'src': 'tx'},
                {'id': '2', 'title': '黄果视频', 'src': 'hg'},
              ],
              'has_more': false,
            });
          }
          final c = Completer<http.Response>();
          gate.add(c);
          return c.future;
        }
        return _json({});
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: AggListPage(kind: 'videos')));
        await _settle(tester);
        expect(find.byKey(const ValueKey('agg-src-tab-tx')), findsOneWidget);
        expect(find.byKey(const ValueKey('agg-src-tab-hg')), findsOneWidget);

        // 切源触发 loading（items 清空）：chips 不消失
        await tester.tap(find.byKey(const ValueKey('agg-src-tab-tx')));
        await tester.pump();
        expect(find.byKey(const ValueKey('agg-src-tab-tx')), findsOneWidget,
            reason: '加载中顶部源 chip 不消失');
        expect(find.byKey(const ValueKey('agg-src-tab-hg')), findsOneWidget,
            reason: '切源时保留其它源 chips');
        expect(gate, isNotEmpty, reason: '第二次请求正在路上');
        // 让第二个请求返回只含 tx 的数据：hg chip 依然保留
        gate.last.complete(_json({
          'items': [
            {'id': '1', 'title': '糖心视频', 'src': 'tx'},
          ],
          'has_more': false,
        }));
        await _settle(tester);
        expect(find.byKey(const ValueKey('agg-src-tab-tx')), findsOneWidget);
        expect(find.byKey(const ValueKey('agg-src-tab-hg')), findsOneWidget,
            reason: '返回数据只有当前源时，其它 catalog 源 chip 仍在');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.16 ③ 左上 tl badges 同槽横向排列', () {
    testWidgets('tl 多个 badge 从左到右同一行、不重叠、不压右上 44px，最多 3 个', (tester) async {
      _setPhone(tester);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 240,
              child: MediaCard(
                item: MediaItem.fromJson({
                  'id': 'tl1',
                  'title': '横排角标',
                  'badges': [
                    {'slot': 'tl', 'text': '已预热', 'tone': 'brand', 'priority': 9},
                    {'slot': 'tl', 'text': 'VIP', 'tone': 'gold', 'priority': 8},
                    {'slot': 'br', 'text': '12集', 'tone': 'accent', 'priority': 7},
                    {'slot': 'bl', 'text': '低优先丢弃', 'tone': 'dark', 'priority': 1},
                  ],
                }),
                src: 'tx',
                videoRatio: false,
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);

      final cover = tester.getRect(find.byKey(const ValueKey('media-card-cover-tl1')));
      final a = tester.getRect(find.text('已预热'));
      final b = tester.getRect(find.text('VIP'));
      final br = tester.getRect(find.text('12集'));
      expect(find.text('低优先丢弃'), findsNothing, reason: '总 badge 数最多 3 个');

      expect((a.center.dy - b.center.dy).abs() < 1.0, isTrue, reason: 'tl 同槽横排同一行');
      expect(b.left > a.right, isTrue, reason: '从左到右依次排列且不重叠');
      expect(a.left >= cover.left, isTrue);
      expect(b.right <= cover.right - 44 + 1, isTrue, reason: '不侵入右上 44px 按钮区');
      expect(a.right <= b.left, isTrue);
      expect(br.center.dx > cover.center.dx, isTrue);
    });
  });

  group('v5.16 ④ 详情点标签进入 TagItemsPage', () {
    testWidgets('传参正确；标签只有当前这一条时排除后为空自动回退不带 exclude，仍展示该条', (tester) async {
      _setPhone(tester);
      final tagReqs = <Map<String, String>>[];
      final tx = sources.firstWhere((s) => s.key == 'tx');
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') {
          return _json({
            'id': 'v100',
            'title': '详情标题',
            'desc': '',
            'cover': '',
            'playable': false,
            'tags': ['人妻'],
            'eps': [
              {'ep': 1, 'id': 'e1'},
            ],
          });
        }
        if (p == '/api/tags/items') {
          final q = Map<String, String>.from(req.url.queryParameters);
          tagReqs.add(q);
          if ((q['exclude'] ?? '').isNotEmpty) {
            // 模拟旧后端：排除当前条目后为空
            return _json({'items': const [], 'total': 0});
          }
          return _json({
            'items': [
              {'id': 'v100', 'title': '只有自身的相关', 'src': 'tx'},
            ],
            'total': 1,
          });
        }
        if (p == '/api/s/done_eps') return _json({'eps': const []});
        if (p == '/api/sub/list' || p == '/api/follow/author/list' || p == '/api/s/related') {
          return _json(const []);
        }
        if (p == '/api/taste/state') return _json({});
        if (p == '/api/ui/layout') return _json({});
        return _json({});
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(
            source: tx,
            item: const MediaItem(id: 'v100', title: '详情标题', cover: '', src: 'tx'),
          ),
        ));
        await _settle(tester);
        expect(find.text('#人妻'), findsOneWidget);
        await tester.tap(find.text('#人妻'));
        await _settle(tester);

        expect(find.byType(TagItemsPage), findsOneWidget);
        expect(tagReqs, isNotEmpty, reason: '进入标签页后应发起 /api/tags/items');
        final first = tagReqs.first;
        expect(first['tags'], '人妻');
        expect(first['src'], 'tx', reason: 'src 应按详情源传入，不应丢失');
        expect(first['exclude'], 'v100', reason: '详情点标签带当前条目排除');
        expect(tagReqs.length, greaterThanOrEqualTo(2), reason: '排除后为空回退再请求一次');
        expect(tagReqs[1].containsKey('exclude'), isFalse);
        expect(tagReqs[1]['src'], 'tx');
        expect(find.text('只有自身的相关'), findsOneWidget, reason: '只有自身时仍展示该条而非空态');
        expect(find.text('该标签下暂时没有更多内容'), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.16 ⑤ 全站多源多分类筛选并集 / 反复切换不丢不串', () {
    test('AggFilterCodec 用 catalog 最长 tab key 解析，tab 自身含冒号不被拆坏', () {
      final catalog = <Map<String, dynamic>>[
        {
          'src': 'cpt',
          'tabs': [
            {'key': 'inc', 'label': '最近入库'},
            {'key': 'cat:cosplay', 'label': 'Cosplay'},
          ],
        },
        {
          'src': 'tx',
          'tabs': [
            {
              'key': 'tag',
              'label': '标签',
              'cats': [
                {'id': 'a', 'name': '人妻'},
              ],
            },
          ],
        },
      ];
      final c = AggFilterCodec.parse('cpt:cat:cosplay', catalog);
      expect(c.src, 'cpt');
      expect(c.tab, 'cat:cosplay');
      expect(c.cat, '');
      final t = AggFilterCodec.parse('tx:tag:人妻', catalog);
      expect(t.src, 'tx');
      expect(t.tab, 'tag');
      expect(t.cat, '人妻');
      expect(AggFilterCodec.parse('tx:tag', catalog).tab, 'tag');
      expect(AggFilterCodec.parse('tx:tag', catalog).cat, '');
    });

    testWidgets('跨源多分类并集可反复勾选；切源 chip 不清其它条件、不隐藏其它源；清空彻底', (tester) async {
      _setPhone(tester, size: const Size(400, 900));
      SharedPreferences.setMockInitialValues({
        'mh_agg_filter_videos': ['tx:tag:人妻', 'hg:hot:热播'],
      });
      final fCalls = <List<String>>[];
      final client = MockClient((req) async {
        if (req.url.path == '/api/agg/filters') {
          return _json({
            'sources': [
              {
                'src': 'tx',
                'name': '糖心',
                'tabs': [
                  {
                    'key': 'tag',
                    'label': '标签',
                    'cats': [
                      {'id': 'a', 'name': '人妻'},
                      {'id': 'b', 'name': '剧情'},
                    ],
                  },
                ],
              },
              {
                'src': 'hg',
                'name': '黄果',
                'tabs': [
                  {
                    'key': 'hot',
                    'label': '热播',
                    'cats': [
                      {'id': 'c', 'name': '热播'},
                      {'id': 'd', 'name': '新片'},
                    ],
                  },
                ],
              },
              {
                'src': 'cpt',
                'name': 'CosplayTele',
                'tabs': [
                  {'key': 'inc', 'label': '最近入库'},
                  {'key': 'cat:cosplay', 'label': 'Cosplay'},
                ],
              },
            ],
          });
        }
        if (req.url.path == '/api/agg/list') {
          final fs = List<String>.from(req.url.queryParametersAll['f'] ?? const []);
          fCalls.add(fs);
          return _json({
            'items': [
              {'id': '1', 'title': '筛选结果', 'src': fs.isEmpty ? 'tx' : AggFilterCodec.srcOf(fs.first)},
            ],
            'has_more': false,
          });
        }
        return _json({});
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: AggListPage(kind: 'videos')));
        await _settle(tester);
        expect(fCalls.last, ['tx:tag:人妻', 'hg:hot:热播'], reason: '启动恢复多源并集条件');
        expect(find.byKey(const ValueKey('agg-src-tab-tx')), findsOneWidget);
        expect(find.byKey(const ValueKey('agg-src-tab-hg')), findsOneWidget);
        expect(find.byKey(const ValueKey('agg-src-tab-cpt')), findsOneWidget);

        // 第一次打开：已有源自动展开，继续加 tx 第二分类 + cpt 冒号 tab
        await tester.tap(find.byKey(const ValueKey('agg-filter-btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        // v5.17: 有二级分类的一级 tab 支持展开/收起
        expect(find.byKey(const ValueKey('agg-filter-cat-tx-tag-剧情')), findsOneWidget);
        final txToggle = find.byKey(const ValueKey('agg-filter-tab-toggle-tx-tag'));
        await tester.ensureVisible(txToggle);
        await tester.tap(txToggle);
        await tester.pump();
        expect(find.byKey(const ValueKey('agg-filter-cat-tx-tag-剧情')), findsNothing,
            reason: '收起后隐藏二级分类');
        await tester.tap(txToggle);
        await tester.pump();
        expect(find.byKey(const ValueKey('agg-filter-cat-tx-tag-剧情')), findsOneWidget,
            reason: '再次点击展开二级分类');
        final txSecond = find.byKey(const ValueKey('agg-filter-cat-tx-tag-剧情'));
        await tester.ensureVisible(txSecond);
        await tester.tap(txSecond);
        await tester.pump();
        expect(find.text('应用（3）'), findsOneWidget);
        final hgRow = find.byKey(const ValueKey('agg-filter-row-hg'));
        await tester.ensureVisible(hgRow);
        await tester.tap(hgRow);
        await tester.pump();
        final cptRow = find.byKey(const ValueKey('agg-filter-row-cpt'));
        await tester.ensureVisible(cptRow);
        await tester.tap(cptRow);
        await tester.pump();
        final cptTab = find.byKey(const ValueKey('agg-filter-tab-cpt-cat:cosplay'));
        await tester.ensureVisible(cptTab);
        await tester.tap(cptTab);
        await tester.pump();
        expect(find.text('应用（4）'), findsOneWidget);
        await tester.tap(find.text('应用（4）'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(fCalls.last,
            ['tx:tag:人妻', 'hg:hot:热播', 'tx:tag:剧情', 'cpt:cat:cosplay'],
            reason: '多源多分类并集 + 含冒号 tab key 原样发出');
        expect((await SharedPreferences.getInstance()).getStringList('mh_agg_filter_videos'),
            ['tx:tag:人妻', 'hg:hot:热播', 'tx:tag:剧情', 'cpt:cat:cosplay']);

        // 再打开：4 项选中态全部恢复
        await tester.tap(find.byKey(const ValueKey('agg-filter-btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.textContaining('已选 4 项'), findsOneWidget);
        expect(
          tester.widget<FilterChip>(find.byKey(const ValueKey('agg-filter-cat-tx-tag-剧情'))).selected,
          isTrue,
        );
        expect(
          tester.widget<FilterChip>(find.byKey(const ValueKey('agg-filter-cat-hg-hot-热播'))).selected,
          isTrue,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('agg-filter-tab-cpt-cat:cosplay')),
            matching: find.byIcon(Icons.check_circle_rounded),
          ),
          findsOneWidget,
        );
        await tester.tap(find.text('关闭'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        // 选源 chip「糖心」：只请求 tx 条件（并集），其它源条件/ chips 保留
        await tester.tap(find.byKey(const ValueKey('agg-src-tab-tx')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(fCalls.last, ['tx:tag:人妻', 'tx:tag:剧情']);
        expect((await SharedPreferences.getInstance()).getStringList('mh_agg_filter_videos'),
            ['tx:tag:人妻', 'hg:hot:热播', 'tx:tag:剧情', 'cpt:cat:cosplay'],
            reason: '选源不销毁其它源条件');
        expect(find.byKey(const ValueKey('agg-src-tab-hg')), findsOneWidget);
        expect(find.byKey(const ValueKey('agg-src-tab-cpt')), findsOneWidget);

        // 选中源时打开面板：仍能看到并编辑其它源
        await tester.tap(find.byKey(const ValueKey('agg-filter-btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const ValueKey('agg-filter-row-hg')), findsOneWidget);
        expect(find.byKey(const ValueKey('agg-filter-row-cpt')), findsOneWidget);
        expect(find.textContaining('已选 4 项'), findsOneWidget);
        await tester.tap(find.text('关闭'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        // 切回全部来源：恢复全部并集请求
        await tester.tap(find.byKey(const ValueKey('agg-src-tab-__all__')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(fCalls.last,
            ['tx:tag:人妻', 'hg:hot:热播', 'tx:tag:剧情', 'cpt:cat:cosplay']);

        // 在选择了源 chip 的情况下给其它源加条件并应用：自动回到全部来源让并集生效
        await tester.tap(find.byKey(const ValueKey('agg-src-tab-tx')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.byKey(const ValueKey('agg-filter-btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        final hgNew = find.byKey(const ValueKey('agg-filter-cat-hg-hot-新片'));
        await tester.ensureVisible(hgNew);
        await tester.tap(hgNew);
        await tester.pump();
        expect(find.text('应用（5）'), findsOneWidget);
        await tester.tap(find.text('应用（5）'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(fCalls.last,
            ['tx:tag:人妻', 'hg:hot:热播', 'tx:tag:剧情', 'cpt:cat:cosplay', 'hg:hot:新片']);
        expect(
          tester.widget<Text>(find.descendant(
            of: find.byKey(const ValueKey('agg-src-tab-__all__')),
            matching: find.text('全部来源'),
          )).style?.fontWeight,
          FontWeight.w700,
          reason: '其它源条件加入后自动回到全部来源',
        );
        expect((await SharedPreferences.getInstance()).getStringList('mh_agg_filter_videos'),
            ['tx:tag:人妻', 'hg:hot:热播', 'tx:tag:剧情', 'cpt:cat:cosplay', 'hg:hot:新片']);

        // 清空：全部条件与 prefs 都清掉
        await tester.tap(find.byKey(const ValueKey('agg-filter-btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('清空'));
        await tester.pump();
        expect(find.text('显示全部内容'), findsOneWidget);
        await tester.tap(find.text('显示全部内容'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(fCalls.last, isEmpty);
        expect((await SharedPreferences.getInstance()).getStringList('mh_agg_filter_videos'), isNull);
        expect(find.byKey(const ValueKey('agg-filter-badge')), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.16 ⑥ 全站选源首屏条数', () {
    testWidgets('选中源 chip 按 catalog 合成该源范围 filters 向后端请求（而非无 f 混排后客户端只剩 2 条）', (tester) async {
      _setPhone(tester, size: const Size(400, 900));
      final fCalls = <List<String>>[];
      final client = MockClient((req) async {
        if (req.url.path == '/api/agg/filters') {
          return _json({
            'sources': [
              {
                'src': 'av591',
                'name': '591AV',
                'tabs': [
                  {'key': 'inc', 'label': '最近入库'},
                  {'key': 'new', 'label': '最新'},
                  {'key': 'hot', 'label': '热门'},
                ],
              },
              {
                'src': 'tx',
                'name': '糖心',
                'tabs': [
                  {'key': 'tag1', 'label': '人妻'},
                ],
              },
            ],
          });
        }
        if (req.url.path == '/api/agg/list') {
          final fs = List<String>.from(req.url.queryParametersAll['f'] ?? const []);
          fCalls.add(fs);
          if (fs.any((f) => f.startsWith('av591:'))) {
            return _json({
              'items': [
                for (var i = 1; i <= 24; i++)
                  {'id': 'av$i', 'title': 'AV视频$i', 'src': 'av591'},
              ],
              'has_more': false,
            });
          }
          // 混排池里 av591 只有 2 条（复现旧逻辑客户端过滤后首屏只剩 2 条）
          return _json({
            'items': [
              {'id': 'av1', 'title': 'AV视频1', 'src': 'av591'},
              {'id': 'av2', 'title': 'AV视频2', 'src': 'av591'},
              for (var i = 1; i <= 22; i++)
                {'id': 'tx$i', 'title': '糖心视频$i', 'src': 'tx'},
            ],
            'has_more': false,
          });
        }
        return _json({});
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: AggListPage(kind: 'videos')));
        await _settle(tester);
        expect(fCalls.last, isEmpty, reason: '默认全部来源不带 f');

        await tester.tap(find.byKey(const ValueKey('agg-src-tab-av591')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(fCalls.last, ['av591:inc', 'av591:new', 'av591:hot'],
            reason: '按 catalog 该源 tabs 合成 source 范围 filters');
        // 首屏应渲染远超 2 条（网格懒构建，至少可见 4 条）
        expect(find.byType(MediaCard).evaluate().length, greaterThan(2),
            reason: '首屏不应只剩 2 条');
        expect(find.text('AV视频1'), findsOneWidget);
        expect(find.text('糖心视频1'), findsNothing, reason: '只展示当前源');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
