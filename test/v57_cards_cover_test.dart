import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/models/models.dart';
import 'package:mediahub_app/screens/favorites_page.dart';
import 'package:mediahub_app/screens/history_page.dart';
import 'package:mediahub_app/screens/me_page.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';
import 'package:mediahub_app/widgets/media_card.dart';
import 'package:mediahub_app/widgets/route_image.dart';

http.Response _json(dynamic body, [int code = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      code,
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
    UiLayout.resetForTest();
  });

  group('v5.7 图文源数量 tag', () {
    test('MediaItem 解析后端整数 imgs/videos', () {
      final it = MediaItem.fromJson({'id': '1', 'title': 't', 'imgs': 12, 'videos': 3});
      expect(it.imgs, 12);
      expect(it.videos, 3);
      final empty = MediaItem.fromJson({'id': '2', 'title': 't2'});
      expect(empty.imgs, 0);
      expect(empty.videos, 0);
      final copied = it.withSrc('cos');
      expect(copied.imgs, 12);
      expect(copied.videos, 3);
    });

    testWidgets('图文源卡片显示 N图 / M视频；0 或缺失不显示；视频源不显示', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Wrap(
            children: const [
              SizedBox(
                width: 160,
                child: MediaCard(
                  item: MediaItem(id: 'c1', title: '图集一', cover: '', src: 'cos', type: 'gallery', imgs: 12, videos: 3),
                  src: 'cos',
                  videoRatio: false,
                ),
              ),
              SizedBox(
                width: 160,
                child: MediaCard(
                  item: MediaItem(id: 'c2', title: '图集二', cover: '', src: 'cos', type: 'gallery', imgs: 0, videos: 0),
                  src: 'cos',
                  videoRatio: false,
                ),
              ),
              SizedBox(
                width: 160,
                child: MediaCard(
                  item: MediaItem(id: 'v1', title: '视频一', cover: '', src: 'tx', type: 'video', imgs: 12, videos: 3),
                  src: 'tx',
                  videoRatio: true,
                ),
              ),
              SizedBox(
                width: 160,
                child: MediaCard(
                  item: MediaItem(id: 'i1', title: '图文条目', cover: '', src: 'unknown', type: 'image', imgs: 5, videos: 0),
                  src: 'unknown',
                  videoRatio: false,
                ),
              ),
            ],
          ),
        ),
      ));
      await tester.pump();
      expect(find.text('12图'), findsOneWidget);
      expect(find.text('3视频'), findsOneWidget);
      expect(find.text('0图'), findsNothing);
      expect(find.text('0视频'), findsNothing);
      expect(find.text('5图'), findsOneWidget, reason: 'type=image 也按图文源显示 tag');
    });

    testWidgets('收藏/我的/历史卡片也显示图文数量 tag', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/taste/list') {
          return _json({
            'total': 1,
            'items': [
              {'src': 'cos', 'id': 'c1', 'title': '收藏图集', 'cover': '', 'imgs': 8, 'videos': 2, 'kind': 'gallery'},
            ],
          });
        }
        if (p == '/api/history') {
          return _json({
            'total': 1,
            'items': [
              {'src': 'cos', 'id': 'c2', 'title': '历史图集', 'cover': '', 'imgs': 7, 'videos': 1, 'kind': 'gallery', 'ts': 1700000000},
            ],
          });
        }
        if (p == '/api/ui/layout') return _json({});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: FavoritesPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('8图'), findsOneWidget);
        expect(find.text('2视频'), findsOneWidget);

        await tester.pumpWidget(const MaterialApp(home: MePage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('8图'), findsOneWidget);
        expect(find.text('2视频'), findsOneWidget);

        await tester.pumpWidget(const MaterialApp(home: HistoryPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('7图'), findsOneWidget);
        expect(find.text('1视频'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.7 海角封面占位回退', () {
    test('social-default.jpg 与 /api/plugins/media/hjw/x/0 都回退 /api/hjw/limg，真实封面保留', () {
      final a = MediaHubApi.coverUrl('hjw', {'id': '123', 'cover': 'social-default.jpg'});
      expect(a, contains('/api/hjw/limg'));
      expect(a, contains('id=123'));
      final b = MediaHubApi.coverUrl('hjw', {'id': '124', 'cover': '/api/plugins/media/hjw/124/0'});
      expect(b, contains('/api/hjw/limg'));
      expect(b, contains('id=124'));
      final c = MediaHubApi.coverUrl('hjw', {'id': '125', 'cover': '/api/hjw/limg?id=125&i=0'});
      expect(c, contains('/api/hjw/limg'));
      final real = MediaHubApi.coverUrl('hjw', {'id': '126', 'cover': 'https://cdn.test/real.jpg'});
      expect(real, contains('real.jpg'));
      expect(real, isNot(contains('/api/hjw/limg')));
    });

    testWidgets('我的喜欢与我的页面 hjw 占位封面仍走 limg 显示', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/taste/list') {
          return _json({
            'total': 1,
            'items': [
              {'src': 'hjw', 'id': 'h1', 'title': '海角帖子', 'cover': '/api/plugins/media/hjw/h1/0', 'kind': 'video'},
            ],
          });
        }
        if (p == '/api/ui/layout') return _json({});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: FavoritesPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        final urls = tester.widgetList<RouteImage>(find.byType(RouteImage)).map((e) => e.url).toList();
        expect(urls.any((u) => u.contains('/api/hjw/limg')), isTrue, reason: '收藏页 hjw 占位封面回退 limg: $urls');

        await tester.pumpWidget(const MaterialApp(home: MePage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        final urls2 = tester.widgetList<RouteImage>(find.byType(RouteImage)).map((e) => e.url).toList();
        expect(urls2.any((u) => u.contains('/api/hjw/limg')), isTrue, reason: '我的页 hjw 占位封面回退 limg: $urls2');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
