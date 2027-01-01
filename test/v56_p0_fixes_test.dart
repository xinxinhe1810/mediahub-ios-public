import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/models/models.dart';
import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/screens/board98_page.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/screens/dy_feed_page.dart';
import 'package:mediahub_app/screens/favorites_page.dart';
import 'package:mediahub_app/screens/global_feed_page.dart';
import 'package:mediahub_app/screens/kind_items_page.dart';
import 'package:mediahub_app/screens/me_page.dart';
import 'package:mediahub_app/screens/source_workspace.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';
import 'package:mediahub_app/state/privacy.dart';
import 'package:mediahub_app/theme/tokens.dart';

http.Response _json(dynamic body, [int code = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      code,
      headers: {'content-type': 'application/json'},
    );

MhVideoController _fakeCtrl([String url = 'https://cdn.test/v.m3u8']) {
  final c = MhVideoController.networkUrl(Uri.parse(url));
  c.value.isInitialized = true;
  c.value.duration = const Duration(seconds: 100);
  c.value.position = const Duration(seconds: 10);
  c.value.size = const Size(1280, 720);
  return c;
}

void _setSize(WidgetTester tester, double width, [double height = 812]) {
  tester.view.physicalSize = Size(width, height);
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
    Privacy.enabled.value = false;
    DetailPage.debugWarmHook = null;
    GlobalFeedPage.debugControllerFactory = null;
    GlobalFeedPage.debugPreloadAlive = 0;
    GlobalFeedPage.debugPreloadPeak = 0;
  });

  tearDown(() {
    GlobalFeedPage.debugControllerFactory = null;
    DetailPage.debugWarmHook = null;
  });

  group('v5.6 P0 推荐流图集/不可播不误播', () {
    testWidgets('GlobalFeedPage 混合 feed：图集条目不调 m3u8、不显示播放失败/解析提示，点按进详情', (tester) async {
      _setSize(tester, 375);
      final m3u8Ids = <String>[];
      final detailIds = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/rec/feed') {
          return _json({
            'items': [
              {'id': 'g1', 'title': 'Cos 图集', 'src': 'cos', 'cover': ''},
              {'id': 'g2', 'title': '海角图文', 'src': 'hjw', 'type': 'gallery', 'cover': ''},
              {'id': 'v1', 'title': '可播视频', 'src': 'tx', 'cover': ''},
            ],
          });
        }
        if (p == '/api/s/detail') {
          final id = req.url.queryParameters['id'] ?? '';
          detailIds.add(id);
          if (id == 'v1') {
            return _json({
              'id': 'v1',
              'title': '可播视频',
              'playable': true,
              'eps': [
                {'ep': 1, 'id': 'e1'}
              ],
            });
          }
          // cos 图集：playable=false 且带 imgs
          return _json({'id': id, 'title': '图集', 'playable': false, 'imgs': ['https://cdn.test/a.jpg'], 'eps': []});
        }
        if (p == '/api/s/m3u8') {
          final id = req.url.queryParameters['id'] ?? '';
          m3u8Ids.add(id);
          return _json({'url': 'https://cdn.test/$id.m3u8', 'route': 'proxy'});
        }
        return _json({});
      });

      final created = <MhVideoController>[];
      GlobalFeedPage.debugControllerFactory = (url, _) {
        final c = _fakeCtrl(url);
        created.add(c);
        return c;
      };

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage()));
        await tester.pump();
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }

        expect(find.text('播放失败 · 点击重试'), findsNothing);
        expect(find.text('解析播放线路中…'), findsNothing);
        expect(find.byKey(const ValueKey('feed-nonplayable-hint')), findsOneWidget);
        expect(find.textContaining('图集'), findsWidgets);

        expect(m3u8Ids, isNot(contains('g1')), reason: 'cos 图集不得解析播放');
        expect(m3u8Ids, isNot(contains('g2')), reason: 'hjw 图集不得解析播放');
        expect(m3u8Ids, contains('v1'), reason: '可播视频仍正常解析');
        expect(detailIds, isNot(contains('g2')), reason: '列表项已标记 gallery 时不请求详情');
        expect(created.where((c) => c.url.contains('g1') || c.url.contains('g2')), isEmpty,
            reason: '图集条目不得创建播放控制器');

        await tester.tap(find.byKey(const ValueKey('feed-nonplayable-hint')));
        await tester.pump();
        // GestureDetector 同时注册了 onTap/onDoubleTap，单击会等双击判定超时后触发
        await tester.pump(const Duration(milliseconds: 420));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(DetailPage), findsOneWidget, reason: '图集条目点按仍可进详情');
      }, () => client);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('DyFeedPage 图集条目不调 m3u8、不显示播放失败，显示图集提示', (tester) async {
      _setSize(tester, 375);
      final m3u8Ids = <String>[];
      final detailIds = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') {
          final id = req.url.queryParameters['id'] ?? '';
          detailIds.add(id);
          return _json({'id': id, 'title': 'Cos 图集', 'playable': false, 'imgs': ['https://cdn.test/a.jpg'], 'eps': []});
        }
        if (p == '/api/s/m3u8') {
          m3u8Ids.add(req.url.queryParameters['id'] ?? '');
          return _json({'url': 'https://cdn.test/x.m3u8', 'route': 'proxy'});
        }
        return _json({});
      });
      final cos = sources.firstWhere((s) => s.key == 'cos');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DyFeedPage(
            source: cos,
            items: const [
              MediaItem(id: 'g1', title: 'Cos 图集', cover: '', src: 'cos', type: 'gallery'),
              MediaItem(id: 'g2', title: 'Cos 图集二', cover: '', src: 'cos'),
            ],
            initialIndex: 0,
          ),
        ));
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }
        expect(find.text('播放失败 · 点击重试'), findsNothing);
        expect(find.byKey(const ValueKey('dy-nonplayable-hint')), findsOneWidget);
        expect(m3u8Ids, isEmpty, reason: '图集/Cos 页不得请求 /api/s/m3u8');
        expect(detailIds, isNot(contains('g1')), reason: '列表已标记 gallery 的条目不请求详情');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('DyFeedPage 详情返回 playable=false 时也不回退裸 m3u8', (tester) async {
      _setSize(tester, 375);
      var m3u8 = 0;
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') {
          return _json({'id': 'x1', 'title': '被限制', 'playable': false, 'offline': true, 'eps': []});
        }
        if (p == '/api/s/m3u8') {
          m3u8++;
          return _json({'url': 'https://cdn.test/x.m3u8', 'route': 'proxy'});
        }
        return _json({});
      });
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DyFeedPage(
            source: tx,
            items: const [MediaItem(id: 'x1', title: '被限制', cover: '', src: 'tx')],
            initialIndex: 0,
          ),
        ));
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }
        expect(m3u8, 0);
        expect(find.byKey(const ValueKey('dy-nonplayable-hint')), findsOneWidget);
        expect(find.text('播放失败 · 点击重试'), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.6 P0 双列网格不溢出', () {
    Future<void> pumpAndCheck(WidgetTester tester, Widget page, Future<http.Response> Function(http.Request) handler, double width) async {
      tester.view.physicalSize = Size(width, 812);
      tester.view.devicePixelRatio = 1.0;
      UiLayout.resetForTest();
      final client = MockClient(handler);
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: page));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(tester.takeException(), isNull, reason: 'width=$width 页面不得 RenderFlex 溢出');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 60));
    }

    List<Map<String, dynamic>> manyItems() => [
          for (var i = 0; i < 4; i++)
            {
              'id': 'i$i',
              'title': '这是一个非常非常长的标题用于验证卡片在窄屏下不会溢出的用例 $i',
              'cover': '',
              'sub': '糖心 · 2026-01-01',
              'duration': '12:34',
              'eps': 12,
            }
        ];

    testWidgets('SourceWorkspace 3:4 图集源在 320/375/390 宽度无溢出', (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final cos = sources.firstWhere((s) => s.key == 'cos');
      for (final w in [320.0, 375.0, 390.0]) {
        await pumpAndCheck(
          tester,
          SourceWorkspace(source: cos, onOpenSwitcher: () {}),
          (req) async {
            if (req.url.path == '/api/s/list') return _json({'items': manyItems(), 'has_more': false});
            return _json({});
          },
          w,
        );
      }
    });

    testWidgets('SourceWorkspace 16:9 视频列表在 320/375/390 宽度无溢出', (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final tx = sources.firstWhere((s) => s.key == 'tx');
      for (final w in [320.0, 375.0, 390.0]) {
        tester.view.physicalSize = Size(w, 812);
        tester.view.devicePixelRatio = 1.0;
        UiLayout.resetForTest();
        final client = MockClient((req) async {
          if (req.url.path == '/api/s/list') return _json({'items': manyItems(), 'has_more': false});
          return _json({});
        });
        await http.runWithClient(() async {
          await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 80));
          // 切到列表（kind=home），渲染 16:9 视频网格
          await tester.tap(find.byKey(const ValueKey('source-bottom-tab-list')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          expect(tester.takeException(), isNull, reason: 'width=$w 视频列表不得溢出');
        }, () => client);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 60));
      }
    });

    testWidgets('Board98 / Favorites / Me / KindItems 窄屏 320 无溢出', (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final board = Board98Page();
      await pumpAndCheck(tester, board, (req) async {
        if (req.url.path == '/api/98t/boards') return _json([{'fid': 155, 'name': '板块'}]);
        if (req.url.path == '/api/98t/board') {
          return _json([for (var i = 0; i < 4; i++) {'tid': '$i', 'title': '帖子长标题 $i', 'author': 'a', 'nimg': 3}]);
        }
        return _json({});
      }, 320);

      await pumpAndCheck(tester, const FavoritesPage(), (req) async {
        if (req.url.path == '/api/taste/list') {
          return _json({'total': 4, 'items': manyItems().map((e) => {...e, 'src': 'tx'}).toList()});
        }
        return _json({});
      }, 320);

      await pumpAndCheck(tester, const MePage(), (req) async {
        if (req.url.path == '/api/taste/list') {
          return _json({'total': 4, 'items': manyItems().map((e) => {...e, 'src': 'tx'}).toList()});
        }
        return _json({});
      }, 320);

      await pumpAndCheck(tester, const KindItemsPage(src: 'tx', kind: 'tag', title: '标签'), (req) async {
        if (req.url.path == '/api/s/list') return _json({'items': manyItems(), 'has_more': false});
        return _json({});
      }, 320);
    });
  });

  group('v5.6 P0 状态栏样式', () {
    test('main.dart 启动时默认用 AppStatusBarStyle.dark（浅底黑字）', () {
      final s = File('lib/main.dart').readAsStringSync();
      expect(s, contains('AppStatusBarStyle.dark'));
      expect(s, isNot(contains('statusBarIconBrightness: Brightness.light')));
    });

    testWidgets('默认浅色页面用深色图标；全屏推荐流 AnnotatedRegion 用浅色图标', (tester) async {
      expect(AppStatusBarStyle.dark.statusBarIconBrightness, Brightness.dark);
      expect(AppStatusBarStyle.dark.statusBarBrightness, Brightness.light);
      expect(AppStatusBarStyle.light.statusBarIconBrightness, Brightness.light);
      expect(AppStatusBarStyle.light.statusBarBrightness, Brightness.dark);

      final client = MockClient((req) async {
        if (req.url.path == '/api/rec/feed') return _json({'items': []});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        final regions = tester.widgetList<AnnotatedRegion<SystemUiOverlayStyle>>(
          find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
        );
        expect(
          regions.any((r) => r.value.statusBarIconBrightness == Brightness.light && r.value.statusBarBrightness == Brightness.dark),
          isTrue,
          reason: '黑色全屏推荐流必须用浅色状态栏图标',
        );
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('DyFeedPage 全屏（非嵌入）也使用浅色状态栏图标', (tester) async {
      final client = MockClient((req) async => _json({}));
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DyFeedPage(
            source: sources.firstWhere((s) => s.key == 'cos'),
            items: const [MediaItem(id: 'g1', title: '图集', cover: '', src: 'cos', type: 'gallery')],
            initialIndex: 0,
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        final regions = tester.widgetList<AnnotatedRegion<SystemUiOverlayStyle>>(
          find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
        );
        expect(
          regions.any((r) => r.value.statusBarIconBrightness == Brightness.light),
          isTrue,
        );
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
