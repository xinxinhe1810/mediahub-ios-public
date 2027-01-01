import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/screens/global_feed_page.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';

http.Response _json(dynamic body, [int code = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      code,
      headers: {'content-type': 'application/json'},
    );

MhVideoController _fakeCtrl() {
  final c = MhVideoController.networkUrl(Uri.parse('https://example.test/v.m3u8'));
  c.value.isInitialized = true;
  c.value.isPlaying = true;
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
    GlobalFeedPage.debugControllerFactory = null;
    GlobalFeedPage.debugPreloadAlive = 0;
    GlobalFeedPage.debugPreloadPeak = 0;
  });

  tearDown(() {
    GlobalFeedPage.debugControllerFactory = null;
    GlobalFeedPage.debugPreloadAlive = 0;
    GlobalFeedPage.debugPreloadPeak = 0;
  });

  testWidgets('加载失败显示失败态与重试；点重试后恢复列表', (tester) async {
    _setPhone(tester);
    GlobalFeedPage.debugControllerFactory = (_, __) => _fakeCtrl();
    var feedCalls = 0;
    final client = MockClient((req) async {
      final p = req.url.path;
      if (p == '/api/rec/feed') {
        feedCalls++;
        if (feedCalls == 1) return _json({'error': 'boom'}, 500);
        return _json({
          'items': [
            {'id': '1', 'title': '恢复后的视频', 'src': 'tx', 'type': 'video', 'cover': ''},
          ],
        });
      }
      if (p == '/api/s/detail') {
        return _json({'id': '1', 'title': '恢复后的视频', 'playable': true});
      }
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
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.text('推荐流加载失败'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(feedCalls, 1);

      await tester.tap(find.text('重试'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pump(const Duration(milliseconds: 120));
      expect(feedCalls, 2);
      expect(find.text('推荐流加载失败'), findsNothing);
      expect(find.text('恢复后的视频'), findsOneWidget);
    }, () => client);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('空推荐流显示「暂时没有推荐内容」', (tester) async {
    _setPhone(tester);
    final client = MockClient((req) async {
      if (req.url.path == '/api/rec/feed') return _json({'items': const []});
      return _json({});
    });
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.text('暂时没有推荐内容'), findsOneWidget);
    }, () => client);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets(
    '推荐流预取/起播对非视频条目不请求 detail/playInfo',
    (tester) async {
      _setPhone(tester);
      GlobalFeedPage.debugControllerFactory = (_, __) => _fakeCtrl();
      final detailHits = <String>[];
      final m3u8Hits = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/rec/feed') {
          return _json({
            'items': [
              {'id': 'img1', 'title': '图文内容', 'src': 'tx', 'type': 'image', 'cover': ''},
            ],
          });
        }
        if (p == '/api/s/detail') {
          detailHits.add('${req.url.queryParameters['id']}');
          return _json({'id': 'img1', 'title': '图文内容', 'playable': false});
        }
        if (p == '/api/s/m3u8') {
          m3u8Hits.add('${req.url.queryParameters['id']}');
          return _json({'url': 'https://cdn.test/a.m3u8', 'route': 'direct'});
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage()));
        await tester.pump();
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }
        expect(detailHits, isEmpty, reason: '非视频条目不应预取 detail');
        expect(m3u8Hits, isEmpty, reason: '非视频条目不应解析 playInfo');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    },
    // 当前实现已在 _doPrepare 入口用 galleryItemHint / unplayableDetailHint 拦掉非视频
    // （global_feed_page.dart:243-252、_ensure:472-475），此处锁死回归。
  );
}
