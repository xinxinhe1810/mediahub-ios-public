import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/screens/global_feed_page.dart';
import 'package:mediahub_app/screens/home_shell.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/state/ui_memory.dart';
import 'package:mediahub_app/widgets/feed_view.dart';

http.Response _json(Object? body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackSettings.resetForTest();
    RoutePrefs.clearMemoryCache();
    UiMemory.clearForTest();
    GlobalFeedPage.debugControllerFactory = (_, __) => _fakeCtrl();
    GlobalFeedPage.debugPreloadAlive = 0;
    GlobalFeedPage.debugPreloadPeak = 0;
  });

  tearDown(() {
    GlobalFeedPage.debugControllerFactory = null;
  });

  test('v5.7 FeedGestures：仅左滑（负速度）进详情，右滑不响应', () {
    expect(FeedGestures.isDetailSwipe(-400), isTrue);
    expect(FeedGestures.isDetailSwipe(-300), isTrue);
    expect(FeedGestures.isDetailSwipe(400), isFalse);
    expect(FeedGestures.isDetailSwipe(300), isFalse);
    expect(FeedGestures.isDetailSwipe(-100), isFalse);
    expect(FeedGestures.isDetailSwipe(0), isFalse);
  });

  testWidgets('v5.7 推荐流右滑不切 tab/不进详情；列表 tab 横滑切 tab', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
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
      if (p == '/api/taste/bans') return _json(const []);
      return _json({});
    });
    int currentIndex() => tester.widget<BottomNavigationBar>(find.byType(BottomNavigationBar)).currentIndex;

    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: HomeShell()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      expect(currentIndex(), 0);
      expect(find.byType(FeedView), findsOneWidget);

      // 推荐流右滑：不切底栏 tab、不进详情
      final gr = await tester.startGesture(const Offset(180, 320));
      await gr.moveBy(const Offset(260, 0));
      await tester.pump();
      await gr.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(currentIndex(), 0, reason: '推荐流不触发顶部分类切换');
      expect(find.byType(DetailPage), findsNothing, reason: '右滑不能进详情');

      // 推荐流左滑：进详情但仍不切底栏 tab
      final gl = await tester.startGesture(const Offset(180, 320));
      await gl.moveBy(const Offset(-260, 0));
      await tester.pump();
      await gl.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      expect(currentIndex(), 0, reason: '推荐流横滑不切底栏 tab');
      expect(find.byType(DetailPage), findsOneWidget, reason: '左滑进详情');
      Navigator.of(tester.element(find.byType(DetailPage))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      // 列表 tab（视频→图文）保持横滑切换
      await tester.tap(find.text('视频').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(currentIndex(), 1);
      final g2 = await tester.startGesture(const Offset(180, 420));
      await g2.moveBy(const Offset(-280, 0));
      await tester.pump();
      await g2.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(currentIndex(), 2, reason: '视频 → 图文 横滑切换');
    }, () => client);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
