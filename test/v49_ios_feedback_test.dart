import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/screens/global_feed_page.dart';
import 'package:mediahub_app/screens/home_shell.dart';
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/screens/source_workspace.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/widgets/swipe_follow_pane.dart';

MhVideoController _fakeCtrl({double durSec = 600, double posSec = 30, bool playing = true}) {
  final c = MhVideoController.networkUrl(Uri.parse('https://example.test/v.m3u8'));
  c.value.isInitialized = true;
  c.value.isPlaying = playing;
  c.value.duration = Duration(milliseconds: (durSec * 1000).round());
  c.value.position = Duration(milliseconds: (posSec * 1000).round());
  c.value.size = const Size(1280, 720);
  return c;
}

http.Response _json(Object? body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackSettings.resetForTest();
    RoutePrefs.clearMemoryCache();
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
    GlobalFeedPage.debugControllerFactory = null;
  });

  tearDown(() {
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
    GlobalFeedPage.debugControllerFactory = null;
  });

  group('v4.9 源站页底部 推荐/列表 tab', () {
    testWidgets('推荐/列表在底部，顶部不再放这组切换（保留其它分类 tab），点列表切 home kind', (tester) async {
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
        expect(kinds, contains('rec'));

        // 底部出现 推荐/列表 两个入口，位置在屏幕下半部
        final recRect = tester.getRect(find.byKey(const ValueKey('source-bottom-tab-rec')));
        final listRect = tester.getRect(find.byKey(const ValueKey('source-bottom-tab-list')));
        expect(recRect.center.dy, greaterThan(812 * 0.6), reason: '推荐入口应在底部');
        expect(listRect.center.dy, greaterThan(812 * 0.6), reason: '列表入口应在底部');
        expect(find.descendant(of: find.byKey(const ValueKey('source-bottom-tab-rec')), matching: find.text('推荐')), findsOneWidget);
        expect(find.descendant(of: find.byKey(const ValueKey('source-bottom-tab-list')), matching: find.text('列表')), findsOneWidget);

        // 推荐模式不显示顶部一级 tab / 二级分类条
        expect(find.text('推荐'), findsOneWidget, reason: '推荐仅出现在底部');
        expect(find.text('列表'), findsOneWidget, reason: '列表仅出现在底部');
        expect(find.text('标签'), findsNothing, reason: '推荐模式不显示顶部一级分类');

        // 点「列表」→ 主列表 kind（tx: home）
        await tester.tap(find.byKey(const ValueKey('source-bottom-tab-list')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(kinds, contains('home'));
        // 列表模式显示顶部分类，列表默认 tab（home）高亮 + 底部列表高亮
        expect(find.text('标签'), findsOneWidget, reason: '列表模式显示其它一级分类');
        final listTabText = tester.widget<Text>(find.descendant(
          of: find.byKey(const ValueKey('source-top-tab-home')),
          matching: find.text('首页'),
        ));
        expect(listTabText.style?.fontWeight, FontWeight.w700, reason: '列表默认 tab 在顶部高亮');
        final listText = tester.widget<Text>(find.descendant(
          of: find.byKey(const ValueKey('source-bottom-tab-list')),
          matching: find.text('列表'),
        ));
        expect(listText.style?.fontWeight, FontWeight.w700);

        // 点「推荐」→ 回到 rec kind
        await tester.tap(find.byKey(const ValueKey('source-bottom-tab-rec')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(kinds.last, 'rec');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('v4.9 推荐流播放时不显示操作提示 + 进度信息层', () {
    testWidgets('播放时隐藏滑动提示/按钮文案，保留标题+进度条+时间；暂停后恢复提示', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final ctrl = _fakeCtrl(durSec: 600, posSec: 30, playing: true);
      GlobalFeedPage.debugControllerFactory = (_, __) => ctrl;
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/rec/feed') {
          return _json({
            'items': [
              {'id': '1', 'title': '推荐视频', 'src': 'tx', 'type': 'video', 'cover': ''},
            ]
          });
        }
        if (p == '/api/s/detail') return _json({'id': '1', 'title': '推荐视频', 'playable': true});
        if (p == '/api/s/m3u8') {
          return _json({
            'url': 'https://cdn.test/a.m3u8',
            'route': 'direct',
            'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
          });
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
        expect(ctrl.value.isPlaying, isTrue);

        // 信息层：标题 + 进度条 + 时间
        expect(find.text('推荐视频'), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        expect(find.text('00:30'), findsOneWidget, reason: '当前播放时间');
        expect(find.text('10:00'), findsOneWidget, reason: '总时长');

        // 播放中：不显示底部操作提示与侧栏按钮文案
        expect(find.textContaining('上滑下一条'), findsNothing, reason: '手势提示文案已移除');
        expect(find.textContaining('轻点暂停'), findsNothing, reason: '手势提示文案已移除');
        expect(find.text('静音'), findsNothing);
        expect(find.text('全屏'), findsNothing);

        // 轻点暂停：提示与按钮文案回来
        await tester.tapAt(const Offset(150, 300));
        await tester.pump(const Duration(milliseconds: 350));
        expect(ctrl.value.isPlaying, isFalse);
        expect(find.textContaining('上滑下一条'), findsNothing, reason: '暂停后也不显示手势提示文案');
        expect(find.text('静音'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v4.9 播放器起播立即隐藏播放按钮/遮罩', () {
    testWidgets('播放位置一开始前进即隐藏，暂停后立即显示', (tester) async {
      final ctrl = _fakeCtrl(posSec: 0, playing: true);
      await tester.pumpWidget(MaterialApp(
        home: PlayerPage(
          url: 'https://example.test/v.m3u8',
          title: '测试片',
          sourceName: '测试源',
          src: 'tx',
          id: '1',
          controller: ctrl,
        ),
      ));
      await tester.pump();
      expect(
        tester.widget<AnimatedOpacity>(find.byKey(const ValueKey('player-center-transport'))).opacity,
        1,
        reason: '起播前显示播放按钮',
      );

      // 播放位置前进（首帧渲染）→ 立即隐藏，不等定时器
      ctrl.value.position = const Duration(milliseconds: 120);
      ctrl.notifyForTesting();
      await tester.pump();
      expect(
        tester.widget<AnimatedOpacity>(find.byKey(const ValueKey('player-center-transport'))).opacity,
        0,
        reason: '位置前进即收起播放按钮',
      );

      // 暂停 → 立即显示
      ctrl.value.isPlaying = false;
      ctrl.value.position = const Duration(milliseconds: 200);
      ctrl.notifyForTesting();
      await tester.pump();
      expect(
        tester.widget<AnimatedOpacity>(find.byKey(const ValueKey('player-center-transport'))).opacity,
        1,
        reason: '暂停才显示播放按钮',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v4.9 tab 左右跟手拖动', () {
    testWidgets('拖动时内容跟随手指位移，不足阈值回弹，过阈值切换', (tester) async {
      final swipes = <int>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SwipeFollowPane(
            onSwipe: swipes.add,
            child: Container(
              key: const ValueKey('pane-child'),
              color: Colors.red,
              alignment: Alignment.topLeft,
              child: const SizedBox(width: 100, height: 100),
            ),
          ),
        ),
      ));
      final before = tester.getTopLeft(find.byKey(const ValueKey('pane-child'))).dx;

      // 小幅拖动：内容跟手位移，松手回弹，不切换
      final g1 = await tester.startGesture(const Offset(400, 300));
      await g1.moveBy(const Offset(-80, 0));
      await tester.pump();
      final during = tester.getTopLeft(find.byKey(const ValueKey('pane-child'))).dx;
      expect(during, lessThan(before - 30), reason: '内容随手指位移');
      await g1.up();
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byKey(const ValueKey('pane-child'))).dx, closeTo(before, 1));
      expect(swipes, isEmpty, reason: '不足阈值不切换');

      // 大幅拖动：过阈值切换 +1
      final g2 = await tester.startGesture(const Offset(400, 300));
      await g2.moveBy(const Offset(-260, 0));
      await tester.pump();
      final during2 = tester.getTopLeft(find.byKey(const ValueKey('pane-child'))).dx;
      expect(during2, lessThan(before - 150));
      await g2.up();
      await tester.pump();
      expect(swipes, [1]);

      // 右滑回退 -1
      final g3 = await tester.startGesture(const Offset(400, 300));
      await g3.moveBy(const Offset(260, 0));
      await tester.pump();
      await g3.up();
      await tester.pump();
      expect(swipes, [1, -1]);
      await tester.pumpAndSettle();
    });

    testWidgets('源站页 body 跟手拖动切换一级 tab 并同步选中态', (tester) async {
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
        expect(kinds.first, 'rec');
        // v5.1: 推荐/列表不在顶部一级分类里 → 禁用横滑
        final feedCenter = tester.getCenter(find.byType(PageView));
        final g0 = await tester.startGesture(feedCenter);
        await g0.moveBy(const Offset(-260, 0));
        await tester.pump();
        await g0.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(kinds.where((k) => k == 'home'), isEmpty, reason: '推荐页横滑不切一级分类');
        expect(find.byType(DetailPage), findsOneWidget, reason: '推荐流左右滑进详情');
        Navigator.of(tester.element(find.byType(DetailPage))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        // 推荐模式无顶部分类条；先切到列表再选顶部一级分类「标签」
        await tester.tap(find.byKey(const ValueKey('source-bottom-tab-list')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tap(find.byKey(const ValueKey('source-top-tab-tag')));
        await tester.pumpAndSettle();
        expect(kinds, contains('tag'), reason: '点击顶部 tab 拉取该 tab 数据（相邻 tab 可预取）');
        final tagPage = find.byKey(const ValueKey('src-tab-tx-tag'));
        Finder tagText() => find.descendant(of: tagPage, matching: find.text('视频A'));
        expect(tagText(), findsWidgets);
        final grid = find.descendant(of: tagPage, matching: find.byType(GridView));
        final center = tester.getCenter(grid);
        final before = tester.getTopLeft(tagText().first);

        // 小幅拖动：跟随位移，不切 tab
        final g1 = await tester.startGesture(center);
        await g1.moveBy(const Offset(-70, 0));
        await tester.pump();
        final during = tester.getTopLeft(tagText().first);
        expect(during.dx, lessThan(before.dx - 25), reason: '列表内容随手指位移');
        await g1.up();
        await tester.pumpAndSettle();
        final listCtrl = tester.widget<PageView>(find.byKey(const ValueKey('source-list-pager'))).controller!;
        expect(listCtrl.page, closeTo(1, 0.05), reason: '小幅拖动回弹不切 tab');

        // 大幅左滑：切到下一个顶部一级 tab（tx: actor），顶部选中态同步
        final g2 = await tester.startGesture(center);
        await g2.moveBy(const Offset(-260, 0));
        await tester.pump();
        await g2.up();
        await tester.pumpAndSettle();
        expect(kinds, contains('actor'), reason: '滑动到相邻 tab 展示其数据（已预取一页）');
        final actorText = tester.widget<Text>(find.descendant(
          of: find.byKey(const ValueKey('source-top-tab-actor')),
          matching: find.text('演员'),
        ));
        expect(actorText.style?.fontWeight, FontWeight.w700, reason: '顶部选中态同步');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('HomeShell 底栏四个内容 tab 跟手横滑切换，纵向滚动不受影响', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final dummy = _fakeCtrl(posSec: 10, playing: true);
      GlobalFeedPage.debugControllerFactory = (_, __) => dummy;
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/ui') return _json({'sources': const []});
        if (p == '/api/src/all') return _json({'groups': const []});
        if (p == '/api/rec/feed') {
          return _json({
            'items': [
              {'id': '1', 'title': '推荐视频', 'src': 'tx', 'type': 'video', 'cover': ''},
            ]
          });
        }
        if (p == '/api/s/detail') return _json({'id': '1', 'title': '推荐视频', 'playable': true});
        if (p == '/api/s/m3u8') {
          return _json({
            'url': 'https://cdn.test/a.m3u8',
            'route': 'direct',
            'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
          });
        }
        if (p == '/api/agg/filters') return _json({'sources': const []});
        if (p == '/api/agg/list') {
          return _json({
            'items': [
              for (var i = 0; i < 8; i++) {'id': '$i', 'title': '聚合$i', 'src': 'tx'}
            ],
            'has_more': false,
          });
        }
        return _json({});
      });
      int currentIndex() => tester.widget<BottomNavigationBar>(find.byType(BottomNavigationBar)).currentIndex;
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: HomeShell()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(currentIndex(), 0);

        // 推荐页横向拖动属于 feed 自己的手势（左右滑进详情），不再跟手切换底栏 tab
        final before = tester.getTopLeft(find.byType(IndexedStack));
        final g = await tester.startGesture(const Offset(180, 300));
        await g.moveBy(const Offset(-80, 0));
        await tester.pump();
        expect(tester.getTopLeft(find.byType(IndexedStack)).dx, closeTo(before.dx, 1), reason: '推荐流不跟手切底栏');
        expect(currentIndex(), 0, reason: '拖动中未松手不切换');
        await g.up();
        await tester.pumpAndSettle();
        expect(currentIndex(), 0, reason: '小幅拖动不切换');
        expect(find.byType(DetailPage), findsNothing, reason: '小幅拖动不误进详情');

        // 大幅左右滑推荐流 → 进详情（v5.7 统一交互），不再切底栏 tab
        final g2 = await tester.startGesture(const Offset(180, 300));
        await g2.moveBy(const Offset(-280, 0));
        await tester.pump();
        await g2.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(DetailPage), findsOneWidget, reason: '推荐流左右滑进详情');
        expect(currentIndex(), 0, reason: '推荐流横滑不再切底栏 tab');
        Navigator.of(tester.element(find.byType(DetailPage))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        // 视频聚合页左滑 → 图文
        await tester.tap(find.text('视频').last);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(currentIndex(), 1, reason: '切到视频 tab');
        final g3 = await tester.startGesture(const Offset(180, 420));
        await g3.moveBy(const Offset(-280, 0));
        await tester.pump();
        await g3.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(currentIndex(), 2, reason: '视频 → 图文');

        // 纵向滚动不影响 tab
        await tester.dragFrom(const Offset(180, 420), const Offset(0, -200));
        await tester.pump();
        expect(currentIndex(), 2, reason: '纵向滚动不切换 tab');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
