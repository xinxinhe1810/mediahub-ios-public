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
import 'package:mediahub_app/widgets/cat_bar.dart';
import 'package:mediahub_app/widgets/feed_top_button.dart';
import 'package:mediahub_app/widgets/feed_view.dart';

http.Response _json(dynamic body, [int code = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      code,
      headers: {'content-type': 'application/json'},
    );

MhVideoController _fakeCtrl({bool playing = false}) {
  final c = MhVideoController.networkUrl(Uri.parse('https://cdn.test/v.m3u8'));
  c.value.isInitialized = true;
  c.value.isPlaying = playing;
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
    GlobalFeedPage.debugControllerFactory = null;
    GlobalFeedPage.debugPreloadAlive = 0;
    GlobalFeedPage.debugPreloadPeak = 0;
  });

  tearDown(() {
    DetailPage.debugWarmHook = null;
    GlobalFeedPage.debugControllerFactory = null;
  });

  MockClient feedClient({List<String>? paths}) {
    return MockClient((req) async {
      paths?.add(req.url.path);
      final p = req.url.path;
      if (p == '/api/s/list') {
        final kind = req.url.queryParameters['kind'] ?? '';
        if (kind == 'rec' || kind.isEmpty) {
          return _json({
            'items': [
              {'id': 'v1', 'title': '视频一', 'src': 'tx', 'cover': '/api/tx/cover?id=v1'},
              {'id': 'v2', 'title': '视频二', 'src': 'tx', 'cover': '/api/tx/cover?id=v2'},
              {'id': 'v3', 'title': '视频三', 'src': 'tx', 'cover': '/api/tx/cover?id=v3'},
            ],
            'has_more': false,
          });
        }
        return _json({'items': const [], 'has_more': false});
      }
      if (p == '/api/rec/feed') {
        return _json({
          'items': [
            {'id': 'v1', 'title': '视频一', 'src': 'tx', 'type': 'video', 'cover': ''},
          ],
        });
      }
      if (p == '/api/s/detail') {
        return _json({
          'id': req.url.queryParameters['id'] ?? 'v1',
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
      if (p == '/api/s/done_eps') return _json({'eps': const []});
      if (p == '/api/sub/list' || p == '/api/follow/author/list' || p == '/api/s/related') return _json(const []);
      return _json({});
    });
  }

  testWidgets('单源推荐流：整屏铺满/无分类条不请求分类/进度条在底栏上方/长按2x/左右滑进详情', (tester) async {
    _setPhone(tester);
    final paths = <String>[];
    final created = <MhVideoController>[];
    GlobalFeedPage.debugControllerFactory = (url, _) {
      final c = _fakeCtrl();
      created.add(c);
      return c;
    };
    DetailPage.debugWarmHook = (_) async {};
    final tx = sources.firstWhere((s) => s.key == 'tx');
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
      await tester.pump();
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(find.byType(FeedView), findsOneWidget);
      // 推荐模式整屏铺满（铺到状态栏/底栏背后）
      final feedRect = tester.getRect(find.byType(FeedView));
      expect(feedRect.left, 0);
      expect(feedRect.top, 0);
      expect(feedRect.width, 375);
      expect(feedRect.height, 812);

      // 推荐模式不渲染顶部分类/二级分类条，也不请求分类
      expect(find.byType(CatBar), findsNothing);
      expect(find.text('标签'), findsNothing);
      expect(paths, isNot(contains('/api/tx/tags')));
      expect(paths, isNot(contains('/api/nav/config')));
      expect(find.text('推荐'), findsOneWidget, reason: '推荐仅出现在底部玻璃条');
      expect(find.text('列表'), findsOneWidget);

      // 进度条 + 时间，且在底部悬浮玻璃条上方不被遮挡
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.text('00:10'), findsOneWidget);
      expect(find.text('01:40'), findsOneWidget);
      final barRect = tester.getRect(find.byKey(const ValueKey('source-bottom-tab-list')));
      final progRect = tester.getRect(find.byType(LinearProgressIndicator));
      expect(progRect.bottom, lessThan(barRect.top), reason: '进度条必须在玻璃条上方');

      // 顶栏搜索/眼睛同组件同尺寸 44
      final search = find.byKey(const ValueKey('source-search-btn'));
      final eye = find.byKey(const ValueKey('source-eye-btn'));
      expect(search, findsOneWidget);
      expect(eye, findsOneWidget);
      expect(tester.widget<FeedTopButton>(search).size, 44);
      expect(tester.widget<FeedTopButton>(eye).size, 44);
      expect(tester.getSize(search), const Size(44, 44));
      expect(tester.getSize(eye), const Size(44, 44));

      // 手势提示文案已移除
      expect(find.textContaining('上滑下一条'), findsNothing);
      expect(find.textContaining('双击喜欢'), findsNothing);

      // 进度条横拖：显示拖动 HUD，且不被左右滑进详情手势抢走
      final prog = find.byType(LinearProgressIndicator);
      final pd = await tester.startGesture(tester.getCenter(prog));
      await pd.moveBy(const Offset(30, 0));
      await pd.moveBy(const Offset(120, 0));
      await tester.pump();
      expect(find.byKey(const ValueKey('feed-drag-hud')), findsOneWidget, reason: '横拖进度条显示 HUD');
      expect(find.byType(DetailPage), findsNothing, reason: '拖进度条不触发进详情');
      await pd.up();
      await tester.pump();
      expect(find.byKey(const ValueKey('feed-drag-hud')), findsNothing);
      expect(find.byType(DetailPage), findsNothing);

      // 长按 2x，松开还原
      final center = tester.getCenter(find.byType(FeedView));
      final lp = await tester.startGesture(center);
      await tester.pump(const Duration(milliseconds: 650));
      expect(created.any((c) => c.playbackSpeed == 2.0), isTrue, reason: '长按 2x 播放');
      await lp.up();
      await tester.pump();
      expect(created.every((c) => c.playbackSpeed == 1.0), isTrue, reason: '松手还原 1x');

      // 左滑进详情；右滑不触发（v5.7 仅左滑）
      final gl = await tester.startGesture(center);
      await gl.moveBy(const Offset(-220, 0));
      await tester.pump();
      await gl.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byType(DetailPage), findsOneWidget, reason: '左滑进详情');
      Navigator.of(tester.element(find.byType(DetailPage))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final gr = await tester.startGesture(center);
      await gr.moveBy(const Offset(220, 0));
      await tester.pump();
      await gr.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byType(DetailPage), findsNothing, reason: '右滑不进详情');
    }, () => feedClient(paths: paths));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('全站推荐流顶栏搜索/眼睛同组件同尺寸 44，且长按 2x 生效', (tester) async {
    _setPhone(tester);
    final created = <MhVideoController>[];
    GlobalFeedPage.debugControllerFactory = (url, _) {
      final c = _fakeCtrl();
      created.add(c);
      return c;
    };
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage()));
      await tester.pump();
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      final search = find.byKey(const ValueKey('feed-search-btn'));
      final eye = find.byKey(const ValueKey('feed-eye-btn'));
      expect(search, findsOneWidget);
      expect(eye, findsOneWidget);
      expect(tester.widget<FeedTopButton>(search).size, 44);
      expect(tester.widget<FeedTopButton>(eye).size, 44);
      expect(tester.getSize(search), const Size(44, 44));
      expect(tester.getSize(eye), const Size(44, 44));

      final center = tester.getCenter(find.byType(FeedView));
      final ctrl = created.first;
      final lp = await tester.startGesture(center);
      await tester.pump(const Duration(milliseconds: 650));
      expect(ctrl.playbackSpeed, 2.0, reason: '全站长按 2x');
      await lp.up();
      await tester.pump();
      expect(ctrl.playbackSpeed, 1.0);
    }, () => feedClient());
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
