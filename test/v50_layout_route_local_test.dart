import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/models/models.dart';
import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/screens/agg_list_page.dart';
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/screens/source_workspace.dart';
import 'package:mediahub_app/services/last_route.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';
import 'package:mediahub_app/widgets/media_card.dart';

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
    UiLayout.resetForTest();
    LastRouteStore.clearMemoryCache();
    RoutePrefs.clearMemoryCache();
    PlaybackSettings.resetForTest();
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
  });

  tearDown(() {
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
  });

  group('v5.0 布局服务端下发', () {
    test('内置默认值与后端默认同值', () {
      expect(UiLayout.defaults.videoColumns, 2);
      expect(UiLayout.defaults.galleryColumns, 2);
      expect(UiLayout.defaults.postColumns, 2);
      expect(UiLayout.defaults.showScore, true);
      expect(UiLayout.defaults.showAuthor, true);
      expect(UiLayout.defaults.showDuration, true);
      expect(UiLayout.defaults.version, 1);
      expect(UiLayout.current.postColumns, 2);
    });

    test('fromJson 解析 columns/card/version，非法值兜底并限制 1~2 列', () {
      final l = UiLayout.fromJson({
        'columns': {'video': 2, 'gallery': 1, 'post': 2},
        'card': {'showScore': false, 'showAuthor': false, 'showDuration': false},
        'version': 3,
      });
      expect(l.videoColumns, 2);
      expect(l.galleryColumns, 1);
      expect(l.postColumns, 2);
      expect(l.showScore, false);
      expect(l.showAuthor, false);
      expect(l.showDuration, false);
      expect(l.version, 3);

      final bad = UiLayout.fromJson({
        'columns': {'video': '9', 'gallery': 0, 'post': 'x'},
        'card': {'showScore': 0, 'showAuthor': 'false'},
      });
      expect(bad.videoColumns, 2);
      expect(bad.galleryColumns, 1);
      expect(bad.postColumns, 2, reason: '缺失/非法列数保持默认');
      expect(bad.showScore, false);
      expect(bad.showAuthor, false);
      expect(bad.showDuration, true);
    });

    test('启动优先用 SharedPreferences 缓存；拉取失败静默保留缓存', () async {
      SharedPreferences.setMockInitialValues({
        UiLayout.prefKey: jsonEncode({
          'columns': {'video': 2, 'gallery': 1, 'post': 1},
          'card': {'showScore': false, 'showAuthor': true, 'showDuration': false},
          'version': 2,
        }),
      });
      await UiLayout.load();
      expect(UiLayout.current.videoColumns, 2);
      expect(UiLayout.current.galleryColumns, 1);
      expect(UiLayout.current.postColumns, 1);
      expect(UiLayout.current.showScore, false);
      expect(UiLayout.current.showDuration, false);

      final client = MockClient((req) async => http.Response('err', 500));
      await http.runWithClient(() async {
        await UiLayout.refresh(force: true);
      }, () => client);
      expect(UiLayout.current.videoColumns, 2, reason: '拉取失败保留缓存值');
      expect(UiLayout.current.postColumns, 1);
    });

    test('拉取成功更新内存并写缓存', () async {
      final client = MockClient((req) async {
        if (req.url.path == '/api/ui/layout') {
          return _json({
            'columns': {'video': 2, 'gallery': 2, 'post': 1},
            'card': {'showScore': false, 'showAuthor': true, 'showDuration': false},
            'version': 5,
          });
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await UiLayout.refresh(force: true);
      }, () => client);
      expect(UiLayout.current.videoColumns, 2);
      expect(UiLayout.current.postColumns, 1);
      expect(UiLayout.current.showScore, false);
      expect(UiLayout.current.version, 5);

      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(UiLayout.prefKey);
      expect(raw, isNotNull);
      final saved = jsonDecode(raw!) as Map;
      expect(saved['columns']['post'], 1);
      expect(saved['card']['showScore'], false);
      expect(saved['version'], 5);
    });

    test('无缓存且拉取失败静默保持默认', () async {
      final client = MockClient((req) async => throw Exception('offline'));
      await http.runWithClient(() async {
        await UiLayout.ensureFresh();
      }, () => client);
      expect(UiLayout.current.postColumns, 2);
      expect(UiLayout.current.videoColumns, 2);
    });
  });

  group('v5.0 帖子两列网格', () {
    Future<void> pumpPostWorkspace(WidgetTester tester, {required List<Map<String, dynamic>> items}) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/list') return _json({'items': items, 'has_more': false});
        return _json({});
      });
      final hjw = sources.firstWhere((s) => s.key == 'hjw');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: hjw, onOpenSwitcher: () {})));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
      }, () => client);
    }

    testWidgets('海角帖子源用 2 列网格（MediaCard）且两卡片同行', (tester) async {
      await pumpPostWorkspace(tester, items: [
        {'id': 'p1', 'title': '帖子一', 'src': 'hjw', 'author': '作者A', 'score': '9', 'duration': '01:20', 'cover': ''},
        {'id': 'p2', 'title': '帖子二', 'src': 'hjw', 'author': '作者B', 'cover': ''},
      ]);
      expect(find.byType(MediaCard), findsNWidgets(2));
      final grid = tester.widget<GridView>(find.byType(GridView).first);
      final del = grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(del.crossAxisCount, 2);
      final r1 = tester.getRect(find.byKey(const ValueKey('post-card-p1')));
      final r2 = tester.getRect(find.byKey(const ValueKey('post-card-p2')));
      expect(r1.top, closeTo(r2.top, 0.5), reason: '两列同一行');
      expect(r2.left, greaterThan(r1.left));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('聚合页帖子 tab 也用 2 列网格', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final client = MockClient((req) async {
        if (req.url.path == '/api/agg/filters') return _json({'sources': []});
        if (req.url.path == '/api/agg/list') {
          return _json({
            'items': [
              {'id': 'p1', 'title': '聚合帖一', 'src': 'hjw', 'cover': ''},
              {'id': 'p2', 'title': '聚合帖二', 'src': '98t', 'cover': ''},
            ],
            'has_more': false,
          });
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: AggListPage(kind: 'posts')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
      }, () => client);
      expect(find.byType(MediaCard), findsNWidgets(2));
      final grid = tester.widget<GridView>(find.byType(GridView).first);
      final del = grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(del.crossAxisCount, 2);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('服务端下发 post=1 时帖子网格单列', (tester) async {
      UiLayout.notifier.value = const UiLayout(videoColumns: 1, galleryColumns: 2, postColumns: 1);
      await pumpPostWorkspace(tester, items: [
        {'id': 'p1', 'title': '帖子一', 'src': 'hjw', 'cover': ''},
        {'id': 'p2', 'title': '帖子二', 'src': 'hjw', 'cover': ''},
      ]);
      final grid = tester.widget<GridView>(find.byType(GridView).first);
      final del = grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(del.crossAxisCount, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('卡片字段开关：hideScore/hideAuthor/hideDuration 生效', (tester) async {
      UiLayout.notifier.value = const UiLayout(showScore: false, showAuthor: false, showDuration: false);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 180,
            child: MediaCard(
              item: const MediaItem(id: '1', title: '卡片', cover: '', src: 'tx', author: '作者甲', score: '8.8', duration: '12:34'),
              src: 'tx',
              videoRatio: false,
            ),
          ),
        ),
      ));
      expect(find.textContaining('作者甲'), findsNothing);
      expect(find.textContaining('热度'), findsNothing);
      expect(find.text('12:34'), findsNothing);
      expect(find.text('卡片'), findsOneWidget);

      UiLayout.notifier.value = UiLayout.defaults;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 180,
            child: MediaCard(
              item: const MediaItem(id: '1', title: '卡片', cover: '', src: 'tx', author: '作者甲', score: '8.8', duration: '12:34'),
              src: 'tx',
              videoRatio: false,
            ),
          ),
        ),
      ));
      expect(find.textContaining('作者甲'), findsOneWidget);
      expect(find.textContaining('热度 8.8'), findsOneWidget);
      expect(find.text('12:34'), findsOneWidget);
    });
  });

  group('v5.0 同源记住上次成功线路', () {
    test('LastRouteStore 持久化 {route,line,ts}，7 天过期清理，线路名匹配', () async {
      await LastRouteStore.save('tx', route: 'direct', line: '线路A');
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString('last_route_tx');
      expect(raw, isNotNull);
      final m = jsonDecode(raw!) as Map;
      expect(m['route'], 'direct');
      expect(m['line'], '线路A');
      expect(m['ts'], isA<int>());

      LastRouteStore.clearMemoryCache();
      final got = await LastRouteStore.get('tx');
      expect(got?.route, 'direct');
      expect(got?.line, '线路A');

      expect(
        LastRouteStore.matchLineIndex([
          {'id': 'l1', 'name': '线路B'},
          {'id': 'l2', 'name': '线路A', 'code': 'A'},
          {'id': '线路A', 'name': '别的'},
        ], '线路A'),
        1,
        reason: '按 name 匹配第一个同名线路',
      );
      expect(LastRouteStore.matchLineIndex([
        {'id': 'x1', 'name': '线路一'},
        {'id': 'x2', 'name': '线路二', 'code': 'line2'},
      ], 'line2'), 1, reason: 'code 匹配');
      expect(LastRouteStore.matchLineIndex([
        {'id': 'x1', 'name': '线路一'},
      ], 'x1'), 0, reason: 'id 匹配');
      expect(LastRouteStore.matchLineIndex([{'id': 'x1', 'name': '线路一'}], '不存在'), isNull);

      // 过期（超过 7 天）→ 不采用并清理
      final old = DateTime.now().millisecondsSinceEpoch - LastRoute.ttlMs - 1000;
      await sp.setString('last_route_tx', jsonEncode({'route': 'proxy', 'line': '线路A', 'ts': old}));
      LastRouteStore.clearMemoryCache();
      expect(await LastRouteStore.get('tx'), isNull);
      expect(sp.getString('last_route_tx'), isNull, reason: '过期缓存被移除');

      await LastRouteStore.save('tx', route: 'local', line: '线路A');
      expect(await LastRouteStore.get('tx'), isNull, reason: 'route=local 不记录');
    });

    test('playInfo 指定上次成功线路：直接按该 route 解析，不跑测序/客户端探测', () async {
      final reqs = <Uri>[];
      final client = MockClient((req) async {
        reqs.add(req.url);
        if (req.url.path == '/api/s/m3u8') {
          return _json({
            'url': 'https://cdn.test/direct.m3u8',
            'route': 'direct',
            'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
          });
        }
        return _json({});
      });
      final info = await http.runWithClient(() async {
        return MediaHubApi.instance.playInfo('tx', 'v1', ep: 1, preferRoute: 'direct');
      }, () => client);
      expect(info.route, 'direct');
      expect(info.url, 'https://cdn.test/direct.m3u8');
      expect(reqs.length, 1, reason: '仅一次 m3u8 请求，不探测客户端规则');
      expect(reqs.first.path, '/api/s/m3u8');
      expect(reqs.first.queryParameters['force_direct'], '1');
    });

    test('上次线路失败（无可播）自动回退测速排序逻辑，并返回新赢家', () async {
      var m3u8Hits = 0;
      final reqs = <Uri>[];
      final client = MockClient((req) async {
        reqs.add(req.url);
        if (req.url.path == '/v4/client-rules') return _json({});
        if (req.url.path == '/api/s/m3u8') {
          m3u8Hits++;
          // 第一次（强直连）失败：无可播地址
          if (req.url.queryParameters['force_direct'] == '1') return _json({});
          return _json({
            'url': 'https://cdn.test/fallback.m3u8',
            'route': 'proxy',
            'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
          });
        }
        return _json({});
      });
      final info = await http.runWithClient(() async {
        return MediaHubApi.instance.playInfo('tx', 'v2', ep: 1, preferRoute: 'direct');
      }, () => client);
      expect(info.route, 'proxy');
      expect(info.url, 'https://cdn.test/fallback.m3u8');
      expect(m3u8Hits, 2, reason: '首选失败后回退排序逻辑再请求一次');
      expect(reqs.any((u) => u.path == '/api/s/m3u8' && !u.queryParameters.containsKey('force_direct')), true);
    });

    test('上次线路超时/异常也回退', () async {
      final client = MockClient((req) async {
        if (req.url.path == '/v4/client-rules') return _json({});
        if (req.url.path == '/api/s/m3u8') {
          if (req.url.queryParameters['force_direct'] == '1') throw Exception('timeout');
          return _json({
            'url': 'https://cdn.test/ok.m3u8',
            'route': 'proxy',
            'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
          });
        }
        return _json({});
      });
      final info = await http.runWithClient(() async {
        return MediaHubApi.instance.playInfo('tx', 'v3', ep: 1, preferRoute: 'direct');
      }, () => client);
      expect(info.route, 'proxy');
      expect(info.url, 'https://cdn.test/ok.m3u8');
    });
  });

  group('v5.0 本地直链播放', () {
    test('m3u8 返回 route=local + /files/... 视为直链：补全 base、不注入代理头', () async {
      final reqs = <Uri>[];
      final client = MockClient((req) async {
        reqs.add(req.url);
        if (req.url.path == '/api/s/m3u8') {
          return _json({
            'url': '/files/tx/v1.mp4',
            'route': 'local',
            'headers': {'Referer': 'https://origin.test/'},
          });
        }
        return _json({});
      });
      final info = await http.runWithClient(() async {
        return MediaHubApi.instance.playInfo('tx', 'v4', ep: 1);
      }, () => client);
      expect(info.route, 'local');
      expect(info.url, endsWith('/files/tx/v1.mp4'));
      expect(info.url.startsWith('http'), true);
      expect(info.headers, isEmpty, reason: '本地直链不带源站/代理头');
      expect(reqs.every((u) => !u.queryParameters.containsKey('force_proxy')), true);
    });

    testWidgets('PlayerPage route=local 显示本地文件，线路面板仅「本地」且不可手动改', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/m3u8') {
          return _json({
            'url': '/files/tx/v1.mp4',
            'route': 'local',
          });
        }
        return _json({});
      });
      String? playedUrl;
      PlayerPage.debugControllerFactory = (url, _, __) {
        playedUrl = url;
        return _fakeCtrl();
      };
      PlayerPage.debugInitializeHook = (_) async {};

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(
          home: PlayerPage(
            url: '',
            title: '本地片',
            sourceName: '糖心',
            src: 'tx',
            id: 'v5',
            route: 'proxy',
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
      }, () => client);

      expect(playedUrl, endsWith('/files/tx/v1.mp4'), reason: '本地直链直接交给播放器，不套代理');
      expect(find.textContaining('本地文件'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('player-route-pill')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('route-opt-local')), findsOneWidget);
      expect(find.text('本地'), findsOneWidget);
      expect(find.byKey(const ValueKey('route-opt-proxy')), findsNothing, reason: '本地不可改线路');
      expect(find.byKey(const ValueKey('route-opt-direct')), findsNothing);

      // 点击「本地」不应关闭面板/切换
      await tester.tap(find.byKey(const ValueKey('route-opt-local')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const ValueKey('route-opt-local')), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
