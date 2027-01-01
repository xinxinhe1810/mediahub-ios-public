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
import 'package:mediahub_app/screens/source_workspace.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';
import 'package:mediahub_app/state/privacy.dart';
import 'package:mediahub_app/state/ui_memory.dart';
import 'package:mediahub_app/widgets/feed_view.dart';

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
    DetailPage.debugWarmHook = null;
    GlobalFeedPage.debugControllerFactory = (_, __) => _fakeCtrl();
    GlobalFeedPage.debugPreloadAlive = 0;
    GlobalFeedPage.debugPreloadPeak = 0;
  });

  tearDown(() {
    DetailPage.debugWarmHook = null;
    GlobalFeedPage.debugControllerFactory = null;
  });

  MockClient listClient({Map<String, dynamic> nav = const {}, List<String>? kinds}) {
    return MockClient((req) async {
      final p = req.url.path;
      if (p == '/api/nav/config') return _json({'ok': true, 'config': nav});
      if (p == '/api/s/list') {
        final kind = req.url.queryParameters['kind'] ?? '';
        kinds?.add(kind);
        if (kind == 'rec' || kind.isEmpty) {
          return _json({
            'items': [
              for (var i = 0; i < 5; i++) {'id': 'r$i', 'title': '推荐视频$i', 'src': 'tx', 'cover': ''},
            ],
            'has_more': false,
          });
        }
        return _json({
          'items': [
            for (var i = 0; i < 40; i++) {'id': 'h$i', 'title': '列表条目$i', 'src': 'tx', 'cover': ''},
          ],
          'has_more': false,
        });
      }
      if (p == '/api/tx/tags') return _json({'tags': const []});
      if (p == '/api/s/detail') {
        return _json({
          'id': req.url.queryParameters['id'] ?? 'r0',
          'title': '视频',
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
      if (p == '/api/taste/bans') return _json(const []);
      if (p == '/api/sub/list' || p == '/api/follow/author/list' || p == '/api/s/related') return _json(const []);
      if (p == '/api/s/done_eps') return _json({'eps': const []});
      return _json({});
    });
  }

  testWidgets('列表默认 tab 取 nav/config tabs[src] 第一个非 rec：顶部高亮 + 底部列表高亮 + 请求同 tab', (tester) async {
    _setPhone(tester);
    final kinds = <String>[];
    final tx = sources.firstWhere((s) => s.key == 'tx');
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(find.byKey(const ValueKey('source-bottom-tab-list')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pump(const Duration(milliseconds: 80));
      expect(kinds, contains('tag'), reason: '列表默认 tab = config tabs 第一个非 rec');
      expect(find.byKey(const ValueKey('source-top-tab-tag')), findsOneWidget);
      final topText = tester.widget<Text>(find.descendant(
        of: find.byKey(const ValueKey('source-top-tab-tag')),
        matching: find.text('标签'),
      ));
      expect(topText.style?.fontWeight, FontWeight.w700, reason: '列表默认 tab 顶部高亮');
      final bottomText = tester.widget<Text>(find.descendant(
        of: find.byKey(const ValueKey('source-bottom-tab-list')),
        matching: find.text('列表'),
      ));
      expect(bottomText.style?.fontWeight, FontWeight.w700, reason: '底部列表保持高亮');
      expect(find.text('列表条目0'), findsOneWidget, reason: '展示数据与当前 tab 一致');
    }, () => listClient(nav: {
          'tabs': {
            'tx': ['tag', 'home', 'rec']
          }
        }, kinds: kinds));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('无 nav 配置时列表默认 tab = 服务端 tabs 顺序第一个非 rec（tx: home）', (tester) async {
    _setPhone(tester);
    final kinds = <String>[];
    final tx = sources.firstWhere((s) => s.key == 'tx');
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(find.byKey(const ValueKey('source-bottom-tab-list')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(kinds, contains('home'));
      final topText = tester.widget<Text>(find.descendant(
        of: find.byKey(const ValueKey('source-top-tab-home')),
        matching: find.text('首页'),
      ));
      expect(topText.style?.fontWeight, FontWeight.w700);
    }, () => listClient(kinds: kinds));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('滚动偏移与推荐 flow index 按 源+tab 记忆：推荐→列表→推荐不重置；分类切换归零', (tester) async {
    _setPhone(tester);
    GlobalFeedPage.debugControllerFactory = (_, __) => _fakeCtrl();
    DetailPage.debugWarmHook = (_) async {};
    final tx = sources.firstWhere((s) => s.key == 'tx');
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // 推荐流滑到第 3 条（index=2）
      final feed = find.byType(PageView).first;
      await tester.drag(feed, const Offset(0, -600));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.drag(feed, const Offset(0, -600));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(UiMemory.feedIndex('tx', 'rec'), 2, reason: '推荐流 index 按 源+tab 记忆');

      // 切列表并滚动
      await tester.tap(find.byKey(const ValueKey('source-bottom-tab-list')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byType(FeedView), findsNothing);
      final gridScrollable = find.descendant(of: find.byType(GridView), matching: find.byType(Scrollable));
      await tester.drag(find.byType(GridView), const Offset(0, -500));
      await tester.pump();
      final offset1 = tester.state<ScrollableState>(gridScrollable).position.pixels;
      expect(offset1, greaterThan(100), reason: '列表已下滚');
      expect(UiMemory.scrollOf('tx', 'home'), greaterThan(100));

      // 切回推荐：index 不重置
      await tester.tap(find.byKey(const ValueKey('source-bottom-tab-rec')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final fv = tester.widget<FeedView>(find.byType(FeedView));
      expect(fv.initialIndex, 2, reason: '切回推荐恢复上次 index');
      expect(find.text('推荐视频2'), findsOneWidget);

      // 再切回列表：滚动偏移恢复不重置到顶部
      await tester.tap(find.byKey(const ValueKey('source-bottom-tab-list')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump(const Duration(milliseconds: 80));
      final restored = tester.state<ScrollableState>(gridScrollable).position.pixels;
      expect(restored, closeTo(offset1, 5), reason: '列表滚动偏移按 源+tab 记忆恢复');

      // 切顶部 tab（标签）再切回首页 tab：各自记忆互不串
      await tester.tap(find.byKey(const ValueKey('source-top-tab-tag')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pump(const Duration(milliseconds: 80));
      final tagOffset = tester.state<ScrollableState>(gridScrollable).position.pixels;
      expect(tagOffset, lessThan(5), reason: '新 tab 从顶部开始');
      await tester.tap(find.byKey(const ValueKey('source-top-tab-home')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump(const Duration(milliseconds: 80));
      final homeOffset = tester.state<ScrollableState>(gridScrollable).position.pixels;
      expect(homeOffset, closeTo(offset1, 5), reason: '首页 tab 独立记忆滚动位置');
    }, () => listClient());
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('列表二级分类切换仍归零滚动', (tester) async {
    _setPhone(tester);
    final tx = sources.firstWhere((s) => s.key == 'tx');
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byKey(const ValueKey('source-bottom-tab-list')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump(const Duration(milliseconds: 80));
      final gridScrollable = find.descendant(of: find.byType(GridView), matching: find.byType(Scrollable));
      await tester.drag(find.byType(GridView), const Offset(0, -500));
      await tester.pump();
      expect(tester.state<ScrollableState>(gridScrollable).position.pixels, greaterThan(100));
      final chip = find.byKey(const ValueKey('cat-chip-分类甲'));
      expect(chip, findsOneWidget);
      await tester.tap(chip);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.state<ScrollableState>(gridScrollable).position.pixels, lessThan(5), reason: '分类切换滚动归零');
    }, () => listClient(nav: {
          'cats': {
            'tx/home': {'order': ['分类甲'], 'hidden': const []}
          }
        }));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
