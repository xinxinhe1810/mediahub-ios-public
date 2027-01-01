import 'dart:async';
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
import 'package:mediahub_app/screens/agg_list_page.dart';
import 'package:mediahub_app/screens/agg_search_page.dart';
import 'package:mediahub_app/screens/author_gallery_pages.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/screens/dy_feed_page.dart';
import 'package:mediahub_app/screens/global_feed_page.dart';
import 'package:mediahub_app/screens/home_shell.dart';
import 'package:mediahub_app/screens/image_viewer_page.dart';
import 'package:mediahub_app/screens/me_page.dart';
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/screens/profile_page.dart';
import 'package:mediahub_app/screens/search_page.dart';
import 'package:mediahub_app/screens/source_workspace.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/source_cats.dart';
import 'package:mediahub_app/services/ui_layout.dart';
import 'package:mediahub_app/state/privacy.dart';
import 'package:mediahub_app/state/server_config.dart';
import 'package:mediahub_app/theme/tokens.dart';
import 'package:mediahub_app/widgets/media_card.dart';
import 'package:mediahub_app/widgets/source_cat_bar.dart';

http.Response _json(dynamic body, [int code = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      code,
      headers: {'content-type': 'application/json'},
    );

void _setPhone(WidgetTester tester, [double width = 375]) {
  tester.view.physicalSize = Size(width, 812);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

MhVideoController _fakeCtrl({bool playing = true}) {
  final c = MhVideoController.networkUrl(Uri.parse('https://example.test/v.m3u8'));
  c.value.isInitialized = true;
  c.value.isPlaying = playing;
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
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    MediaHubApi.clearTasteBansCache();
    UiLayout.resetForTest();
    Privacy.enabled.value = false;
    DetailPage.debugWarmHook = null;
    GlobalFeedPage.debugControllerFactory = null;
    GlobalFeedPage.debugPreloadAlive = 0;
    GlobalFeedPage.debugPreloadPeak = 0;
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
    PlayerPage.debugOpenUrlHook = null;
    ServerConfig.headers = {};
    ServerConfig.name = 'MediaHub';
    MediaHubApi.extraHeaders = const {};
    MediaHubApi.baseUrl = 'http://127.0.0.1:8890';
  });

  tearDown(() {
    Privacy.enabled.value = false;
    DetailPage.debugWarmHook = null;
    GlobalFeedPage.debugControllerFactory = null;
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
    PlayerPage.debugOpenUrlHook = null;
  });

  group('v5.6 修复复检：我的页 vid 回退', () {
    testWidgets('追更/下载行只有 vid 时仍用正确 id 打开 DetailPage', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/taste/list') return _json({'total': 0, 'items': const []});
        if (p == '/api/sub/list') {
          return _json([
            {
              'src': 'tx',
              'vid': 'sub-v2',
              'title': '追更短剧',
              'total_eps': 10,
              'local_eps': 2,
              'pending_eps': 8,
            },
          ]);
        }
        if (p == '/api/jobs') {
          return _json([
            {'src': 'tx', 'vid': 'job-v3', 'title': '下载影片', 'done': 2, 'total': 5, 'failed': 0, 'eps': const []},
          ]);
        }
        if (p == '/api/s/detail') {
          final id = req.url.queryParameters['id'];
          return _json({'id': id, 'title': '详情', 'playable': false, 'imgs': const []});
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: MePage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        await tester.tap(find.text('追更'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tap(find.text('追更短剧 ›'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(DetailPage), findsOneWidget);
        expect(tester.widget<DetailPage>(find.byType(DetailPage)).item.id, 'sub-v2');
        Navigator.of(tester.element(find.byType(DetailPage))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        await tester.tap(find.text('下载').first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tap(find.text('详情'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(DetailPage), findsOneWidget);
        expect(tester.widget<DetailPage>(find.byType(DetailPage)).item.id, 'job-v3');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.6 修复复检：播放器蒙眼不被切集/换线绕过', () {
    testWidgets('蒙眼时切集失败不恢复旧集播放；关闭蒙眼也不自动播放（原为暂停）', (tester) async {
      _setPhone(tester);
      final c1 = _fakeCtrl(playing: true);
      final c2 = _fakeCtrl(playing: false);
      PlayerPage.debugControllerFactory = (_, __, ___) => c2;
      var initCalls = 0;
      PlayerPage.debugInitializeHook = (_) async {
        initCalls++;
        throw StateError('init failed');
      };
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/m3u8') {
          return _json({
            'url': 'https://cdn.test/${req.url.queryParameters['ep'] ?? 1}.m3u8',
            'route': 'direct',
            'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
          });
        }
        return _json({});
      });
      const eps = [
        Episode(id: 'e1', ep: 1, title: '第1集'),
        Episode(id: 'e2', ep: 2, title: '第2集'),
      ];
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: PlayerPage(
            url: 'https://example.test/v.m3u8',
            title: '蒙眼切集',
            sourceName: '测试源',
            src: 'tx',
            id: '1',
            episodes: eps,
            controller: c1,
          ),
        ));
        await tester.pump();
        // 先暂停，再开启蒙眼（记录的真实状态是暂停）
        await c1.pause();
        await tester.pump();
        Privacy.enabled.value = true;
        await tester.pump();
        expect(find.byKey(const ValueKey('player-privacy-cover')), findsOneWidget);

        await tester.tap(find.text('下一集'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pump(const Duration(milliseconds: 250));
        expect(initCalls, greaterThanOrEqualTo(1));
        expect(c1.value.isPlaying, isFalse, reason: '蒙眼时切集失败不得直接恢复播放旧集');

        Privacy.enabled.value = false;
        await tester.pump();
        expect(c1.value.isPlaying, isFalse, reason: '切集失败不得改写蒙眼前的暂停状态');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('蒙眼时换线失败不恢复播放；直接播放走隐私感知', (tester) async {
      _setPhone(tester);
      final c1 = _fakeCtrl(playing: true);
      final c2 = _fakeCtrl(playing: false);
      PlayerPage.debugControllerFactory = (_, __, ___) => c2;
      PlayerPage.debugInitializeHook = (_) async {
        throw StateError('init failed');
      };
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/m3u8') {
          final force = req.url.queryParameters['force_proxy'] == '1';
          return _json({
            'url': force ? 'https://cdn.test/proxy.m3u8' : 'https://cdn.test/direct.m3u8',
            'route': force ? 'proxy' : 'direct',
            'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
          });
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: PlayerPage(
            url: 'https://example.test/v.m3u8',
            title: '蒙眼换线',
            sourceName: '测试源',
            src: 'tx',
            id: '1',
            route: 'direct',
            controller: c1,
          ),
        ));
        await tester.pump();
        await c1.pause();
        await tester.pump();
        Privacy.enabled.value = true;
        await tester.pump();

        await tester.tap(find.byKey(const ValueKey('player-route-pill')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('route-opt-proxy')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 250));
        expect(c1.value.isPlaying, isFalse, reason: '蒙眼时换线失败不得恢复播放');
        Privacy.enabled.value = false;
        await tester.pump();
        expect(c1.value.isPlaying, isFalse, reason: '换线失败不得改写蒙眼前的暂停状态');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.6 修复复检：bans 格式与缓存', () {
    testWidgets('tasteBans 解析 src|vid 字符串、src/id 与 map，并做 canonicalSrc 归一', (tester) async {
      var hits = 0;
      final client = MockClient((req) async {
        if (req.url.path == '/api/taste/bans') {
          hits++;
          return _json([
            'dy|b12dbde13c86ebcd',
            't98|4026833',
            'tx/keep1',
            {'src': 'hg', 'vid': 'v9'},
          ]);
        }
        return _json({});
      });
      await http.runWithClient(() async {
        final bans = await MediaHubApi.instance.tasteBans();
        expect(bans, contains('dy/b12dbde13c86ebcd'));
        expect(bans, contains('98t/4026833'));
        expect(bans, contains('tx/keep1'));
        expect(bans, contains('hg/v9'));
        expect(bans, isNot(contains('dy|b12dbde13c86ebcd')));

        // 60s 缓存：第二次不请求网络
        final again = await MediaHubApi.instance.tasteBans();
        expect(again, bans);
        expect(hits, 1);

        await MediaHubApi.instance.tasteBans(refresh: true);
        expect(hits, 2);
      }, () => client);
    });

    testWidgets('SourceWorkspace 整页被 ban 时自动续拉下一页且用 canonicalSrc 匹配', (tester) async {
      _setPhone(tester);
      final pages = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/list') {
          final page = req.url.queryParameters['page'] ?? '1';
          pages.add(page);
          if (page == '1') {
            return _json({
              'items': [
                {'id': 'ban1', 'title': '被屏蔽', 'cover': ''},
              ],
              'has_more': true,
            });
          }
          return _json({
            'items': [
              {'id': 'keep2', 'title': '第二页保留', 'cover': ''},
            ],
            'has_more': false,
          });
        }
        if (p == '/api/taste/bans') {
          return _json(['tx|ban1']);
        }
        if (p == '/api/nav/config') return _json({});
        return _json({});
      });
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tap(find.byKey(const ValueKey('source-bottom-tab-list')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 160));
        expect(pages, containsAll(['1', '2']), reason: '第一页全被 ban 且 has_more 时必须自动续拉');
        expect(find.text('第二页保留'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('SourceWorkspace 全部页都被 ban 时续拉有上限，不会死循环', (tester) async {
      _setPhone(tester);
      var calls = 0;
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/list') {
          calls++;
          return _json({
            'items': [
              {'id': 'ban-$calls', 'title': '被屏蔽$calls', 'cover': ''},
            ],
            'has_more': true,
          });
        }
        if (p == '/api/taste/bans') {
          return _json([for (var i = 1; i <= 20; i++) 'tx|ban-$i']);
        }
        return _json({});
      });
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tap(find.byKey(const ValueKey('source-bottom-tab-list')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(calls, lessThanOrEqualTo(7), reason: '连续整页被 ban 的自动续拉必须有页数上限（另加相邻 tab 1 次第1页预取）');
        expect(find.byType(MediaCard), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('AggSearchPage bans 晚到后回刷已渲染条目', (tester) async {
      _setPhone(tester);
      final bansGate = Completer<void>();
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/bridge/sources') {
          return _json({
            'plugins': [
              {'key': 'tx', 'name': '糖心', 'enabled': true},
            ],
            'native': [],
          });
        }
        if (p == '/api/taste/bans') {
          await bansGate.future;
          return _json(['tx|bad1']);
        }
        if (p == '/api/bridge/start') return _json({'qid': 'q1'});
        if (p == '/api/bridge/poll') {
          return _json({
            'items': [
              {'src': 'tx', 'vid': 'keep1', 'title': '保留项', 'cover': ''},
              {'src': 'tx', 'vid': 'bad1', 'title': '屏蔽项', 'cover': ''},
            ],
            'rev': 2,
            'done': true,
          });
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: AggSearchPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.enterText(find.byType(TextField).first, '关键词');
        await tester.tap(find.text('搜索'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 800));
        await tester.pump(const Duration(milliseconds: 800));
        expect(find.text('保留项'), findsOneWidget);
        expect(find.text('屏蔽项'), findsOneWidget, reason: 'bans 未返回前先展示');

        bansGate.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('保留项'), findsOneWidget);
        expect(find.text('屏蔽项'), findsNothing, reason: 'bans 晚到后必须回刷已渲染列表');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.6 修复复检：状态栏样式', () {
    Finder darkRegions() => find.byWidgetPredicate(
          (w) => w is AppStatusBar && !w.light,
          description: 'AppStatusBar(dark)',
        );
    Finder lightRegions() => find.byWidgetPredicate(
          (w) => w is AppStatusBar && w.light,
          description: 'AppStatusBar(light)',
        );

    testWidgets('HomeShell 切换 tab：feed 浅色，其余浅色页面深色', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/rec/feed') return _json({'items': const []});
        if (p == '/api/agg/list') return _json({'items': const [], 'has_more': false});
        if (p == '/api/taste/list') return _json({'total': 0, 'items': const []});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: HomeShell()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(lightRegions(), findsWidgets, reason: '推荐 tab 黑色全屏用浅色状态栏');
        await tester.tap(find.text('视频'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(darkRegions(), findsWidgets, reason: '视频 tab 浅色页面用深色状态栏');
        final home = tester.widgetList<AppStatusBar>(find.byType(AppStatusBar)).firstWhere((w) => !w.light);
        expect(home.light, isFalse);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('浅色根页声明 dark；图集查看器声明 light', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') return _json({'id': 'v1', 'title': '视频', 'playable': false});
        if (p == '/api/taste/list') return _json({'total': 0, 'items': const []});
        if (p == '/api/s/list') return _json({'items': const [], 'has_more': false});
        if (p == '/api/agg/list') return _json({'items': const [], 'has_more': false});
        if (p == '/api/ui/layout') return _json({});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: MePage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(darkRegions(), findsWidgets, reason: 'MePage dark');
        await tester.pumpWidget(const MaterialApp(home: SearchPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(darkRegions(), findsWidgets, reason: 'SearchPage dark');
        await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: sources.firstWhere((s) => s.key == 'tx'), onOpenSwitcher: () {})));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(darkRegions(), findsWidgets, reason: 'SourceWorkspace dark');
        await tester.pumpWidget(MaterialApp(home: AggListPage(kind: 'videos')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(darkRegions(), findsWidgets, reason: 'AggListPage dark');
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(
            source: sources.firstWhere((s) => s.key == 'tx'),
            item: const MediaItem(id: 'v1', title: '视频', cover: '', src: 'tx'),
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(darkRegions(), findsWidgets, reason: 'DetailPage dark');
        await tester.pumpWidget(const MaterialApp(home: ImageViewerPage(images: const [], title: '图')));
        await tester.pump();
        expect(lightRegions(), findsWidgets, reason: 'ImageViewerPage black background uses light icons');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('DyFeedPage embedded 不自带浅色状态栏', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async => _json({}));
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            backgroundColor: Colors.black,
            body: DyFeedPage(
              source: sources.firstWhere((s) => s.key == 'cos'),
              items: const [MediaItem(id: 'g1', title: '图集', cover: '', src: 'cos', type: 'gallery')],
              initialIndex: 0,
              embedded: true,
            ),
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        final regions = tester.widgetList<AnnotatedRegion<SystemUiOverlayStyle>>(
          find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
        );
        expect(regions.any((r) => r.value.statusBarIconBrightness == Brightness.light), isFalse,
            reason: '嵌入单源页时不设置浅色状态栏');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.6 修复复检：推荐流图集按钮与暂时态', () {
    testWidgets('GlobalFeed 图集隐藏静音/线路/全屏，只保留喜欢/详情，且提示文案正确', (tester) async {
      _setPhone(tester);
      final m3u8Ids = <String>[];
      final detailIds = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/rec/feed') {
          return _json({
            'items': [
              {'id': 'g1', 'title': 'Cos 图集', 'src': 'cos', 'type': 'gallery', 'cover': ''},
            ],
          });
        }
        if (p == '/api/s/detail') {
          detailIds.add(req.url.queryParameters['id'] ?? '');
          return _json({'id': 'g1', 'title': 'Cos 图集', 'playable': false, 'imgs': ['https://cdn.test/a.jpg'], 'eps': []});
        }
        if (p == '/api/s/m3u8') {
          m3u8Ids.add(req.url.queryParameters['id'] ?? '');
          return _json({'url': 'https://cdn.test/a.m3u8', 'route': 'direct'});
        }
        return _json({});
      });
      final created = <MhVideoController>[];
      GlobalFeedPage.debugControllerFactory = (url, _) {
        final c = _fakeCtrl(playing: false);
        created.add(c);
        return c;
      };
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage()));
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }
        expect(find.byKey(const ValueKey('feed-nonplayable-hint')), findsOneWidget);
        expect(find.byKey(const ValueKey('feed-fullscreen-btn')), findsNothing, reason: '图集不得显示全屏按钮');
        expect(find.text('线路'), findsNothing, reason: '图集不得显示线路按钮');
        expect(find.text('静音'), findsNothing, reason: '图集不得显示静音按钮');
        expect(find.text('喜欢'), findsOneWidget);
        expect(find.text('详情'), findsOneWidget);
        expect(find.textContaining('双击喜欢'), findsNothing, reason: '手势提示文案已移除');
        expect(find.textContaining('轻点暂停'), findsNothing);
        expect(find.text('点击进入详情'), findsNothing, reason: '去掉重复副行');
        expect(m3u8Ids, isEmpty);
        expect(detailIds, isEmpty, reason: '列表已标记 gallery，不必请求详情');
        expect(created, isEmpty);
        expect(await RoutePrefs.manualVideo('cos'), isNull, reason: '图集不得改线路偏好');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('详情 fetching/transient 不永久锁定：失败提示可重试，重试成功后恢复', (tester) async {
      _setPhone(tester);
      var m3u8Calls = 0;
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/rec/feed') {
          return _json({
            'items': [
              {'id': 'v1', 'title': '暂时抓取中', 'src': 'tx', 'cover': ''},
            ],
          });
        }
        if (p == '/api/s/detail') {
          return _json({
            'id': 'v1',
            'title': '暂时抓取中',
            'playable': false,
            'reason': 'fetching',
            'fetching': true,
            'retryable': true,
            'transient': true,
            'notice': '正在从源站抓取，请稍后重试',
            'eps': [],
          });
        }
        if (p == '/api/s/m3u8') {
          m3u8Calls++;
          if (m3u8Calls == 1) return _json({'reason': 'fetching', 'notice': '正在从源站抓取'});
          return _json({
            'url': 'https://cdn.test/v1.m3u8',
            'route': 'proxy',
            'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
          });
        }
        return _json({});
      });
      final created = <MhVideoController>[];
      GlobalFeedPage.debugControllerFactory = (url, _) {
        final c = _fakeCtrl(playing: false);
        created.add(c);
        return c;
      };
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage()));
        await tester.pump();
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }
        expect(find.byKey(const ValueKey('feed-nonplayable-hint')), findsNothing,
            reason: 'fetching 属于暂时态，不能永久锁成图集/不可播');
        expect(find.text('播放失败 · 点击重试'), findsWidgets);
        expect(m3u8Calls, 1);

        await tester.tap(find.byIcon(Icons.play_arrow_rounded).first);
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }
        expect(m3u8Calls, greaterThanOrEqualTo(2), reason: '暂时态必须允许重试');
        expect(created, isNotEmpty, reason: '重试成功后应恢复起播');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.6 修复复检：作者页', () {
    testWidgets('98t 作者页没有图集项时不显示「图集」tab，也不会空白', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/follow/author/list') return _json(const []);
        if (p == '/api/98t/author') {
          return _json({
            'items': [
              {'tid': '101', 'title': '帖子1', 'replies': 3},
              {'tid': '102', 'title': '帖子2', 'replies': 4},
            ],
            'author': {'openable': true},
          });
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: AuthorPage(src: '98t', name: 'u1')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 140));
        expect(find.text('帖子1'), findsOneWidget);
        expect(find.text('图集'), findsNothing, reason: '无图集项时不展示空筛选 tab');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('_initFollow 尊重 enabled=0 不显示已关注', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/follow/author/list') {
          return _json([
            {'src': 'caoliu', 'aid': '作者A', 'name': '作者A', 'enabled': 0},
          ]);
        }
        if (p == '/api/s/author') {
          return _json({'items': [{'id': 'p1', 'title': '作品1', 'cover': ''}], 'has_more': false});
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: AuthorPage(src: 'caoliu', name: '作者A')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 140));
        expect(find.text('已关注'), findsNothing);
        expect(find.text('＋ 关注'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('_initFollow 晚到结果不覆盖用户刚手动切换的关注状态', (tester) async {
      _setPhone(tester);
      final followGate = Completer<void>();
      var toggleCalls = 0;
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/follow/author/list') {
          await followGate.future;
          return _json(const []);
        }
        if (p == '/api/follow/author/toggle') {
          toggleCalls++;
          return _json({'ok': true});
        }
        if (p == '/api/s/author') {
          return _json({'items': [{'id': 'p1', 'title': '作品1', 'cover': ''}], 'has_more': false});
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: AuthorPage(src: 'caoliu', name: '作者A')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.text('＋ 关注'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(toggleCalls, 1);
        expect(find.text('已关注'), findsOneWidget);

        followGate.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('已关注'), findsOneWidget, reason: '晚到的关注清单结果不得覆盖手动切换');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.6 修复复检：我的页静默刷新', () {
    testWidgets('详情返回后静默刷新：不清空列表、不闪 spinner、失败保留旧列表', (tester) async {
      _setPhone(tester);
      var listCalls = 0;
      final gate = Completer<void>();
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/taste/list') {
          listCalls++;
          if (listCalls == 1) {
            return _json({
              'total': 1,
              'items': [
                {'src': 'tx', 'id': 'v1', 'title': '旧条目', 'cover': ''},
              ],
            });
          }
          await gate.future;
          throw Exception('refresh failed');
        }
        if (p == '/api/s/detail') return _json({'id': 'v1', 'title': '旧条目', 'playable': false});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: MePage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('旧条目'), findsOneWidget);

        await tester.tap(find.text('旧条目'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(DetailPage), findsOneWidget);
        Navigator.of(tester.element(find.byType(DetailPage))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(listCalls, 2);
        expect(find.byType(CupertinoActivityIndicator), findsNothing, reason: '静默刷新不得闪 spinner');
        expect(find.descendant(of: find.byType(MePage), matching: find.text('旧条目')), findsOneWidget,
            reason: '静默刷新不得清空列表');

        gate.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.descendant(of: find.byType(MePage), matching: find.text('旧条目')), findsOneWidget,
            reason: '静默刷新失败保留旧列表');
        expect(find.text('加载失败，请稍后重试'), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.6 修复复检：设置页 headers 外发', () {
    testWidgets('导入 A 的 headers 后改成 B：清空 headers、提示并只向 B 发不带 token 的请求', (tester) async {
      _setPhone(tester);
      final captured = <Map<String, String>>[];
      final hosts = <String>[];
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/ui') {
          hosts.add(req.url.host);
          final h = <String, String>{};
          req.headers.forEach((k, v) => h[k.toLowerCase()] = v);
          captured.add(h);
          return _json({'sources': const []});
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: ServerSettingsPage()));
        await tester.pump(const Duration(milliseconds: 50));
        final fields = find.byType(TextField);
        await tester.enterText(
          fields.at(2),
          '{"name":"A","baseUrl":"http://a.example:8890/","token":"secret-a","headers":{"X-Client":"ios"}}',
        );
        await tester.tap(find.text('导入配置'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Authorization'), findsOneWidget);

        // 手动把地址改到 B
        await tester.enterText(fields.at(1), 'http://b.example:8890');
        await tester.pump();
        expect(find.textContaining('已更改地址，已清除导入的请求头'), findsOneWidget);

        await tester.tap(find.text('测试连接'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(hosts.last, 'b.example');
        expect(captured.last['authorization'], isNull, reason: '不能把 A 的 token 发给 B');
        expect(captured.last['x-client'], isNull);

        await tester.tap(find.text('保存并应用'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
      }, () => client);
      expect(ServerConfig.headers, isEmpty);
      expect(MediaHubApi.extraHeaders, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.7 修复复检：二级分类统一多选', () {
    testWidgets('多选并集：点新项累积，再点已选项取消；面板同样多选', (tester) async {
      var selected = <String>{};
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (ctx, setState) => Column(
              children: [
                SourceCatBar(
                  cats: const [SourceCat('人妻', count: 12), SourceCat('熟女')],
                  selected: selected,
                  onChanged: (next) => setState(() => selected = next),
                ),
              ],
            ),
          ),
        ),
      ));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('cat-chip-人妻')));
      await tester.pump();
      expect(selected, {'人妻'});
      await tester.tap(find.byKey(const ValueKey('cat-chip-熟女')));
      await tester.pump();
      expect(selected, {'人妻', '熟女'}, reason: '多选必须累积并集而不是截断');
      expect(find.byKey(const ValueKey('cat-filter-badge')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('cat-filter-badge')), matching: find.text('2')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('cat-chip-人妻')));
      await tester.pump();
      expect(selected, {'熟女'}, reason: '再点已选项取消该分类');
      await tester.tap(find.byKey(const ValueKey('cat-chip-熟女')));
      await tester.pump();
      expect(selected, isEmpty, reason: '取消全部回到无筛选');
      expect(find.byKey(const ValueKey('cat-filter-badge')), findsNothing);

      // 筛选面板同样多选，按钮显示已选 2
      await tester.tap(find.byKey(const ValueKey('cat-filter-btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('cat-option-人妻')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('cat-option-熟女')));
      await tester.pump();
      expect(find.text('应用筛选（已选 2）'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('cat-filter-apply')));
      await tester.pumpAndSettle();
      expect(selected, {'人妻', '熟女'});
    });
  });

  group('v5.6 修复复检：工作流与回退 URL', () {
    test('ios-build.yml 配置 concurrency 避免 PR 重复堆跑', () {
      final s = File('.github/workflows/ios-build.yml').readAsStringSync();
      expect(s, contains('concurrency:'));
      expect(s, contains(r'group: ios-${{ github.ref }}'));
      expect(s, contains('cancel-in-progress: true'));
    });

    test('dy/feed 直连失败回退 playUrl 补 force_proxy=1，本地直链不补', () {
      final dy = dyFeedFallbackPlayUrl('tx', 'v1');
      final dyUri = Uri.parse(dy);
      expect(dyUri.path, '/api/s/m3u8');
      expect(dyUri.queryParameters['force_proxy'], '1');
      expect(dyUri.queryParameters['src'], 'tx');
      expect(dyUri.queryParameters['ep'], '1');

      final feed = feedFallbackPlayUrl('tx', 'v2');
      final feedUri = Uri.parse(feed);
      expect(feedUri.path, '/api/s/m3u8');
      expect(feedUri.queryParameters['force_proxy'], '1');

      final local = dyFeedFallbackPlayUrl('local', '3');
      expect(Uri.parse(local).queryParameters['force_proxy'], isNull);
      final av = feedFallbackPlayUrl('av', '4');
      expect(Uri.parse(av).queryParameters['force_proxy'], isNull);
    });
  });
}
