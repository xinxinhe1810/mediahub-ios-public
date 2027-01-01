import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/screens/agg_list_page.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/screens/global_feed_page.dart';
import 'package:mediahub_app/screens/home_shell.dart';
import 'package:mediahub_app/screens/source_workspace.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';
import 'package:mediahub_app/state/privacy.dart';
import 'package:mediahub_app/state/ui_memory.dart';

http.Response _json(dynamic body, [int code = 200]) => http.Response.bytes(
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
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    UiLayout.resetForTest();
    UiMemory.clearForTest();
    Privacy.enabled.value = false;
    DetailPage.debugWarmHook = (_) async {};
    GlobalFeedPage.debugControllerFactory = (_, __) => _fakeCtrl();
    GlobalFeedPage.debugPreloadAlive = 0;
    GlobalFeedPage.debugPreloadPeak = 0;
  });

  tearDown(() {
    DetailPage.debugWarmHook = null;
    GlobalFeedPage.debugControllerFactory = null;
  });

  int bottomIndex(WidgetTester tester) =>
      tester.widget<BottomNavigationBar>(find.byType(BottomNavigationBar)).currentIndex;

  Finder aggPage(String kind) =>
      find.byWidgetPredicate((w) => w is AggListPage && w.kind == kind, skipOffstage: false);

  /// 全站（HomeShell）三列表横向 PageView 的 mock：视频/图文/帖子各返回不同标题数据。
  MockClient homeClient(Map<String, int> aggCalls) {
    return MockClient((req) async {
      final p = req.url.path;
      if (p == '/api/s/ui') return _json({'sources': const []});
      if (p == '/api/src/all') return _json({'groups': const []});
      if (p == '/api/rec/feed') {
        return _json({
          'items': [
            {'id': 'r1', 'title': '推荐视频', 'src': 'tx', 'type': 'video', 'cover': ''},
          ]
        });
      }
      if (p == '/api/s/detail') return _json({'id': 'r1', 'title': '推荐视频', 'playable': true});
      if (p == '/api/s/m3u8') {
        return _json({
          'url': 'https://cdn.test/a.m3u8',
          'route': 'direct',
          'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
        });
      }
      if (p == '/api/agg/filters') return _json({'sources': const []});
      if (p == '/api/agg/list') {
        final kind = req.url.queryParameters['kind'] ?? 'video';
        aggCalls[kind] = (aggCalls[kind] ?? 0) + 1;
        final prefix = {'video': '视频', 'image': '图文', 'post': '帖子'}[kind] ?? '聚合';
        final idp = {'video': 'v', 'image': 'i', 'post': 'p'}[kind] ?? 'x';
        return _json({
          'items': [
            for (var i = 0; i < 36; i++)
              {'id': '$idp$i', 'title': '$prefix卡片$i', 'src': 'tx', 'cover': ''}
          ],
          'has_more': false,
        });
      }
      if (p == '/api/taste/bans') return _json(const []);
      return _json({});
    });
  }

  testWidgets('全站列表3页 PageView：跟手露出相邻页内容，滑动后底栏同步，推荐流不切 tab', (tester) async {
    _setPhone(tester);
    final aggCalls = <String, int>{};
    final client = homeClient(aggCalls);
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: HomeShell()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(bottomIndex(tester), 0);
      final pager = find.byKey(const ValueKey('home-list-pager'), skipOffstage: false);
      expect(pager, findsOneWidget);
      final pv = tester.widget<PageView>(pager);
      expect(pv.allowImplicitScrolling, isTrue, reason: '列表 PageView 需预构建相邻页');
      expect(pv.childrenDelegate.estimatedChildCount, 3, reason: '视频/图文/帖子 3 页');
      expect(pv.dragStartBehavior, DragStartBehavior.down);

      await tester.tap(find.text('视频').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(bottomIndex(tester), 1);

      // 拖动中：相邻图文页已真实渲染并随手指露出
      final g = await tester.startGesture(const Offset(300, 400));
      await g.moveBy(const Offset(-150, 0));
      await tester.pump();
      final ctrl = tester.widget<PageView>(pager).controller!;
      expect(ctrl.page, greaterThan(0.1), reason: 'PageView 跟手位移');
      final imgCard = find.byKey(const ValueKey('post-card-tx-i0'));
      expect(imgCard, findsOneWidget, reason: '相邻图文页已预构建真实卡片');
      final rect = tester.getRect(imgCard);
      expect(rect.left, lessThan(375), reason: '相邻图文内容已露在屏幕内');

      // 滑过半：落点为图文，底栏选中态同步
      await g.moveBy(const Offset(-220, 0));
      await tester.pump();
      await g.up();
      await tester.pumpAndSettle();
      expect(bottomIndex(tester), 2, reason: '视频 → 图文 底栏同步');

      // 图文页再左滑到帖子
      await tester.drag(pager, const Offset(-320, 0));
      await tester.pumpAndSettle();
      expect(bottomIndex(tester), 3, reason: '图文 → 帖子');

      // 帖子页右滑回到图文
      await tester.drag(pager, const Offset(320, 0));
      await tester.pumpAndSettle();
      expect(bottomIndex(tester), 2);

      // 视频页右滑不能滑到推荐流（推荐不在 PageView 中）
      await tester.tap(find.text('视频').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(bottomIndex(tester), 1);
      await tester.drag(pager, const Offset(320, 0));
      await tester.pumpAndSettle();
      expect(bottomIndex(tester), 1, reason: '列表页右滑不能进入推荐流');

      // 推荐流：横滑不切底部 tab；左滑仍由 FeedView 进详情
      await tester.tap(find.text('推荐').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(bottomIndex(tester), 0);
      final gr = await tester.startGesture(const Offset(180, 320));
      await gr.moveBy(const Offset(260, 0));
      await tester.pump();
      await gr.up();
      await tester.pumpAndSettle();
      expect(bottomIndex(tester), 0, reason: '推荐流右滑不切 tab');

      final gl = await tester.startGesture(const Offset(180, 320));
      await gl.moveBy(const Offset(-260, 0));
      await tester.pump();
      await gl.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      expect(bottomIndex(tester), 0, reason: '推荐流左滑仍不切底部 tab');
      expect(find.byType(DetailPage), findsOneWidget, reason: '推荐流左滑进详情由 FeedView 处理');
      Navigator.of(tester.element(find.byType(DetailPage))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
    }, () => client);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('全站列表各页滚动位置/已加载分页保留（切换不重拉）', (tester) async {
    _setPhone(tester);
    final aggCalls = <String, int>{};
    final client = homeClient(aggCalls);
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: HomeShell()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await tester.tap(find.text('视频').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(bottomIndex(tester), 1);

      Finder videoGrid() => find.descendant(
            of: find.descendant(of: aggPage('videos'), matching: find.byType(GridView)),
            matching: find.byType(Scrollable),
          );
      await tester.drag(find.descendant(of: aggPage('videos'), matching: find.byType(GridView)), const Offset(0, -500));
      await tester.pump();
      final offset = tester.state<ScrollableState>(videoGrid()).position.pixels;
      expect(offset, greaterThan(100), reason: '视频页已下滚');
      final callsBefore = aggCalls['video'] ?? 0;

      final pager = find.byKey(const ValueKey('home-list-pager'));
      await tester.drag(pager, const Offset(-320, 0));
      await tester.pumpAndSettle();
      expect(bottomIndex(tester), 2);
      await tester.drag(pager, const Offset(320, 0));
      await tester.pumpAndSettle();
      expect(bottomIndex(tester), 1);
      expect(tester.state<ScrollableState>(videoGrid()).position.pixels, closeTo(offset, 5),
          reason: '视频页滚动位置保留');
      expect(aggCalls['video'], callsBefore, reason: '返回视频页不重新请求');

      // 切到推荐（IndexedStack 保留分页器状态）再回来
      await tester.tap(find.text('推荐').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(bottomIndex(tester), 0);
      await tester.tap(find.text('视频').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(bottomIndex(tester), 1);
      expect(tester.state<ScrollableState>(videoGrid()).position.pixels, closeTo(offset, 5),
          reason: '推荐↔列表切换后列表页滚动仍保留');
      expect(aggCalls['video'], callsBefore, reason: '推荐↔列表切换不重拉视频页');
    }, () => client);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  group('单源列表横向 PageView', () {
    MockClient sourceClient(
      Map<String, int> listCalls, {
      bool failFirstTag = false,
    }) {
      return MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/nav/config') {
          return _json({
            'ok': true,
            'config': {
              'tabs': {
                'tx': ['home', 'tag', 'actor', 'inc', 'rec']
              },
              'cats': {
                'tx/home': {'order': ['分类甲'], 'hidden': const []},
                'tx/tag': {'order': ['分类乙'], 'hidden': const []},
              },
            },
          });
        }
        if (p == '/api/s/list') {
          final kind = req.url.queryParameters['kind'] ?? '';
          final page = req.url.queryParameters['p'] ?? '1';
          final nth = (listCalls['$kind:$page'] ?? 0) + 1;
          listCalls['$kind:$page'] = nth;
          if (kind == 'tag' && failFirstTag && page == '1' && nth == 1) {
            return _json({'error': 'boom'}, 500);
          }
          final label = {
            'rec': '推荐',
            'home': '首页',
            'tag': '标签',
            'actor': '演员',
            'inc': '入库',
          }[kind] ?? kind;
          final n = kind == 'home' ? 40 : 24;
          return _json({
            'items': [
              for (var i = 0; i < n; i++)
                {
                  'id': '$kind$i',
                  'title': '$label条目$i',
                  'src': 'tx',
                  'cover': '',
                  if (kind == 'rec') 'type': 'video',
                }
            ],
            'has_more': true,
          });
        }
        if (p == '/api/tx/tags') return _json({'tags': const [], 'actors': const []});
        if (p == '/api/taste/bans') return _json(const []);
        if (p == '/api/s/detail') {
          return _json({
            'id': 'rec0',
            'title': '推荐条目0',
            'playable': true,
            'eps': [
              {'ep': 1, 'id': 'e1'}
            ],
          });
        }
        if (p == '/api/s/m3u8') {
          return _json({
            'url': 'https://cdn.test/v.m3u8',
            'route': 'direct',
            'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
          });
        }
        if (p == '/api/sub/list' || p == '/api/follow/author/list' || p == '/api/s/related') return _json(const []);
        if (p == '/api/s/done_eps') return _json({'eps': const []});
        return _json({});
      });
    }

    Future<void> openList(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('source-bottom-tab-list')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      await tester.pump(const Duration(milliseconds: 80));
    }

    testWidgets('相邻 tab 只预取第1页且不重复请求；滑动切 tab 同步顶部选中态', (tester) async {
      _setPhone(tester);
      final calls = <String, int>{};
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        // 推荐模式不渲染横向 PageView
        expect(find.byKey(const ValueKey('source-list-pager')), findsNothing,
            reason: '推荐模式不渲染列表 PageView');
        expect(calls.keys.where((k) => k.startsWith('home') || k.startsWith('tag')), isEmpty,
            reason: '推荐模式不预取列表 tab');

        await openList(tester);
        final pager = find.byKey(const ValueKey('source-list-pager'));
        expect(pager, findsOneWidget);
        final pv = tester.widget<PageView>(pager);
        expect(pv.allowImplicitScrolling, isTrue);
        expect(pv.dragStartBehavior, DragStartBehavior.down);

        // 当前 home：只预取相邻 tag 的第1页，actor/inc 不请求
        expect(calls['home:1'], 1);
        expect(calls['tag:1'], 1, reason: '相邻 tag 预取第1页');
        expect(calls['actor:1'], isNull, reason: '非相邻 tab 不预取');
        expect(calls['inc:1'], isNull, reason: '非相邻 tab 不预取');
        expect(calls.keys.where((k) => k.endsWith(':2')), isEmpty, reason: '预取只拉第1页');

        final homeHighlight = tester.widget<Text>(find.descendant(
          of: find.byKey(const ValueKey('source-top-tab-home')),
          matching: find.text('首页'),
        ));
        expect(homeHighlight.style?.fontWeight, FontWeight.w700);

        // 左滑到 tag：顶部选中态同步，tag 不重复请求，现在预取 actor
        await tester.drag(pager, const Offset(-320, 0));
        await tester.pumpAndSettle();
        final tagText = tester.widget<Text>(find.descendant(
          of: find.byKey(const ValueKey('source-top-tab-tag')),
          matching: find.text('标签'),
        ));
        expect(tagText.style?.fontWeight, FontWeight.w700, reason: '横滑后顶部 tab 选中态同步');
        expect(find.text('标签条目0'), findsOneWidget);
        expect(calls['tag:1'], 1, reason: '滑到已预取的 tag 不重复请求');
        expect(calls['actor:1'], 1, reason: '继续预取新相邻的 actor 第1页');
        expect(calls['inc:1'], isNull, reason: '仍只预取相邻 1 个');
        expect(calls.keys.where((k) => k.endsWith(':2')), isEmpty, reason: '预取只拉第1页');

        // 左滑到 actor：inc 预取；回滑 tag 不重复请求
        await tester.drag(pager, const Offset(-320, 0));
        await tester.pumpAndSettle();
        expect(find.text('演员条目0'), findsOneWidget);
        expect(calls['actor:1'], 1);
        expect(calls['inc:1'], 1, reason: 'actor 的相邻 inc 预取第1页');
        await tester.drag(pager, const Offset(320, 0));
        await tester.pumpAndSettle();
        expect(calls['tag:1'], 1, reason: '回滑到 tag 不重复请求');
        expect(calls['home:1'], 1, reason: 'home 保持预取结果不重复请求');
      }, () => sourceClient(calls));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('推荐模式不响应横滑切 tab：左滑仍是 FeedView 进详情', (tester) async {
      _setPhone(tester);
      final calls = <String, int>{};
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byKey(const ValueKey('source-list-pager')), findsNothing);
        await tester.drag(find.byType(PageView).first, const Offset(260, 0));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('source-list-pager')), findsNothing, reason: '右滑仍不出现列表 PageView');
        expect(find.byType(DetailPage), findsNothing, reason: '右滑不切 tab 也不进详情');
        expect(calls.keys.where((k) => k != 'rec:1'), isEmpty, reason: '推荐模式横滑不请求列表 tab');

        final gl = await tester.startGesture(const Offset(180, 360));
        await gl.moveBy(const Offset(-260, 0));
        await tester.pump();
        await gl.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 180));
        expect(find.byType(DetailPage), findsOneWidget, reason: '推荐流左滑进详情');
        Navigator.of(tester.element(find.byType(DetailPage))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(calls.keys.where((k) => k.startsWith('home') || k.startsWith('tag')), isEmpty,
            reason: '推荐模式横滑不切一级 tab');
      }, () => sourceClient(calls));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('预取失败切过去自动重载不空白', (tester) async {
      _setPhone(tester);
      final calls = <String, int>{};
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await openList(tester);
        expect(calls['tag:1'], 1, reason: '预取请求 1 次并失败');
        final pager = find.byKey(const ValueKey('source-list-pager'));
        await tester.drag(pager, const Offset(-320, 0));
        await tester.pumpAndSettle();
        expect(calls['tag:1'], 2, reason: '切到预取失败的 tag 自动重载一次');
        expect(find.text('标签条目0'), findsOneWidget, reason: '重载成功展示数据不空白');
      }, () => sourceClient(calls, failFirstTag: true));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('各 tab 独立保留滚动/二级分类状态；顶部 tab 点击动画切换', (tester) async {
      _setPhone(tester);
      final calls = <String, int>{};
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await openList(tester);
        final pager = find.byKey(const ValueKey('source-list-pager'));

        // home 选二级分类「分类甲」，滚动到底部附近记忆位置
        final homePage = find.byKey(const ValueKey('src-tab-tx-home'));
        final tagPage = find.byKey(const ValueKey('src-tab-tx-tag'));
        await tester.tap(find.byKey(const ValueKey('cat-chip-分类甲')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        Finder gridOf(Finder page) => find.descendant(
              of: find.descendant(of: page, matching: find.byType(GridView), skipOffstage: false),
              matching: find.byType(Scrollable),
              skipOffstage: false,
            );
        await tester.drag(
          find.descendant(of: homePage, matching: find.byType(GridView)),
          const Offset(0, -500),
        );
        await tester.pump();
        final homeOffset = tester.state<ScrollableState>(gridOf(homePage)).position.pixels;
        expect(homeOffset, greaterThan(100));
        final homeCalls = calls['home:1'] ?? 0;

        // 滑到 tag：tag 自己从顶部开始、分类选择独立（分类甲不在 tag 页、分类乙未选中）
        await tester.drag(pager, const Offset(-320, 0));
        await tester.pumpAndSettle();
        expect(tester.state<ScrollableState>(gridOf(tagPage)).position.pixels, lessThan(5),
            reason: '新 tab 从顶部开始');
        expect(find.byKey(const ValueKey('cat-chip-分类甲')), findsNothing);
        final tagChip = tester.widget<Text>(find.descendant(
          of: find.byKey(const ValueKey('cat-chip-分类乙')),
          matching: find.text('分类乙'),
        ));
        expect(tagChip.style?.color, isNot(Colors.white), reason: 'tag 二级分类未选中');

        // 滑回 home：滚动位置与二级分类选中态都保留，不重新请求
        await tester.drag(pager, const Offset(320, 0));
        await tester.pumpAndSettle();
        expect(tester.state<ScrollableState>(gridOf(homePage)).position.pixels, closeTo(homeOffset, 5),
            reason: 'home 滚动位置保留');
        expect(calls['home:1'], homeCalls, reason: '切回 home 不重复请求第1页');
        final homeChip = tester.widget<Text>(find.descendant(
          of: find.byKey(const ValueKey('cat-chip-分类甲')),
          matching: find.text('分类甲'),
        ));
        expect(homeChip.style?.color, Colors.white, reason: 'home 二级分类选中态保留');

        // 顶部 tab 点击：动画滚到目标页（中途处于两页之间），结束后选中 tag
        await tester.tap(find.byKey(const ValueKey('source-top-tab-tag')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 90));
        final ctrl = tester.widget<PageView>(pager).controller!;
        final midPage = ctrl.page ?? 0;
        expect(midPage, greaterThan(0.0), reason: '点击顶部 tab 使用动画切页');
        expect(midPage, lessThan(1.0), reason: '动画过程中不闪跳');
        await tester.pumpAndSettle();
        expect((tester.widget<PageView>(pager).controller!.page ?? 0), closeTo(1, 0.01));
        final tagText = tester.widget<Text>(find.descendant(
          of: find.byKey(const ValueKey('source-top-tab-tag')),
          matching: find.text('标签'),
        ));
        expect(tagText.style?.fontWeight, FontWeight.w700);
      }, () => sourceClient(calls));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
