import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/models/models.dart';
import 'package:mediahub_app/services/client_resolver.dart';
import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/screens/agg_list_page.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/screens/global_feed_page.dart';
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';

MhVideoController _fakeCtrl({double durSec = 100, double posSec = 50, bool playing = true}) {
  final c = MhVideoController.networkUrl(Uri.parse('https://example.test/v.m3u8'));
  c.value.isInitialized = true;
  c.value.isPlaying = playing;
  c.value.duration = Duration(milliseconds: (durSec * 1000).round());
  c.value.position = Duration(milliseconds: (posSec * 1000).round());
  c.value.size = const Size(1920, 1080);
  return c;
}

http.Response _json(Map<String, dynamic> body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );

http.Response _playInfoResp(String route, String url) => _json({
      'url': url,
      'route': route,
      'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
    });

MockClient _playClient({String route = 'direct'}) {
  return MockClient((req) async {
    if (req.url.path == '/api/s/m3u8') {
      return _playInfoResp(route, 'https://cdn.test/$route.m3u8');
    }
    return _json({});
  });
}

Future<void> _openPlayerOnRoute(WidgetTester tester, MhVideoController ctrl,
    {List<Episode> episodes = const [], String src = 'tx', String id = '1'}) async {
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (ctx) => Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () {
              Navigator.of(ctx).push(MaterialPageRoute(
                builder: (_) => PlayerPage(
                  url: 'https://example.test/v.m3u8',
                  title: '测试片',
                  sourceName: '测试源',
                  src: src,
                  id: id,
                  episodes: episodes,
                  controller: ctrl,
                ),
              ));
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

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

  group('v4.4 推荐流 → 详情解析复用（短 TTL 缓存）', () {
    test('detail 短 TTL 命中不重复回源，refresh 强制回源，key 含 src/id', () async {
      MediaHubApi.clearDetailCache();
      var hits = 0;
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/detail') {
          hits++;
          return _json({'id': req.url.queryParameters['id'], 'title': '详情${hits}', 'imgs': const [], 'playable': false});
        }
        return _json({});
      });
      await http.runWithClient(() async {
        final a = await MediaHubApi.instance.detail('cpt', '42');
        final b = await MediaHubApi.instance.detail('cpt', '42');
        expect(identical(a, b), isTrue, reason: '同 key 直接复用同一解析结果对象');
        expect(hits, 1);
        await MediaHubApi.instance.detail('cpt', '42', refresh: true);
        expect(hits, 2, reason: 'refresh 强制回源');
        await MediaHubApi.instance.detail('cpt', '43');
        expect(hits, 3, reason: '不同 id 走独立缓存键');
      }, () => client);
    });

    test('playInfo 缓存键含 ep 与线路偏好：同 key 命中，换线路重新解析', () async {
      MediaHubPlayInfoApi.clearCache();
      var hits = 0;
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/m3u8') {
          hits++;
          final q = req.url.queryParameters;
          final force = q['force_proxy'] == '1' ? 'proxy' : (q['force_direct'] == '1' ? 'direct' : 'auto');
          return _playInfoResp(force, 'https://cdn.test/$force-${q['ep']}.m3u8');
        }
        return _json({});
      });
      await http.runWithClient(() async {
        final a = await MediaHubApi.instance.playInfo('tx', '1', ep: 1, forceDirect: true);
        final b = await MediaHubApi.instance.playInfo('tx', '1', ep: 1, forceDirect: true);
        expect(a.url, b.url);
        expect(hits, 1);
        await MediaHubApi.instance.playInfo('tx', '1', ep: 2, forceDirect: true);
        expect(hits, 2, reason: '不同 ep 重新解析');
        await MediaHubApi.instance.playInfo('tx', '1', ep: 1, forceProxy: true);
        expect(hits, 3, reason: '不同线路偏好重新解析');
      }, () => client);
    });

    testWidgets('详情页优先复用推荐流已解析 detail，命中时首帧即显示标题且不再请求详情', (tester) async {
      MediaHubApi.clearDetailCache();
      var detailHits = 0;
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/detail') {
          detailHits++;
          return _json({'id': '42', 'title': '缓存标题', 'imgs': const [], 'playable': false});
        }
        return _json({});
      });
      final cpt = sources.firstWhere((s) => s.key == 'cpt');
      await http.runWithClient(() async {
        // 模拟推荐流预热
        await MediaHubApi.instance.detail('cpt', '42');
        expect(detailHits, 1);
        await tester.pumpWidget(MaterialApp(home: DetailPage(source: cpt, item: const MediaItem(id: '42', title: '列表标题', cover: '', src: 'cpt', type: 'image'))));
        await tester.pump();
        expect(find.text('缓存标题'), findsOneWidget, reason: '缓存命中时进入详情即渲染，无需等待回源');
        expect(detailHits, 1, reason: '进详情不再重复请求 detail');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('v4.4 播放器手势：右滑/下滑退出 + 仅进度条带 seek', () {
    testWidgets('中部右滑返回上一页', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _openPlayerOnRoute(tester, _fakeCtrl());
      expect(find.byType(PlayerPage), findsOneWidget);
      await tester.timedDragFrom(const Offset(40, 240), const Offset(180, 0), const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.byType(PlayerPage), findsNothing);
      expect(find.text('open'), findsOneWidget);
    });

    testWidgets('中部下滑返回上一页', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _openPlayerOnRoute(tester, _fakeCtrl());
      expect(find.byType(PlayerPage), findsOneWidget);
      await tester.timedDragFrom(const Offset(180, 180), const Offset(0, 200), const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.byType(PlayerPage), findsNothing);
      expect(find.text('open'), findsOneWidget);
    });

    testWidgets('仅底部进度条带内横滑 seek，中部横滑不再 seek', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(
        home: PlayerPage(
          url: 'https://example.test/v.m3u8',
          title: '手势',
          sourceName: '测试源',
          src: 'tx',
          id: '1',
          controller: _fakeCtrl(),
        ),
      ));
      await tester.pump();

      // 中部横滑：不 seek
      await tester.timedDragFrom(const Offset(300, 240), const Offset(-170, 0), const Duration(milliseconds: 400));
      await tester.pump();
      expect(find.textContaining('快进'), findsNothing);
      expect(find.textContaining('快退'), findsNothing);
      expect(find.textContaining('松手返回'), findsNothing);
      await tester.pump(const Duration(milliseconds: 1200));

      // 进度条带内横滑：seek HUD
      final sliderRect = tester.getRect(find.byType(Slider));
      await tester.timedDragFrom(Offset(sliderRect.center.dx - 80, sliderRect.center.dy + 40), const Offset(150, 0),
          const Duration(milliseconds: 400));
      await tester.pump();
      expect(find.textContaining('快进'), findsWidgets);

      await tester.pump(const Duration(seconds: 2));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('v4.4 播放器线路显示与手动切换', () {
    testWidgets('胶囊显示真实线路；点开列表打勾当前项；手动选择重新解析并写偏好', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final client = _playClient(route: 'direct');
      ClientResolver.instance.loadRulesFromJson({
        'rules': [
          {
            'source': 'tx',
            'enabled': true,
            'allowedHosts': ['cdn.test'],
            'play': {
              'urlTemplate': 'https://cdn.test/v_{id}.m3u8',
              'extract': {'type': 'json_path', 'expr': 'url'},
            },
          }
        ]
      });
      PlayerPage.debugControllerFactory = (_, __, ___) => _fakeCtrl();
      PlayerPage.debugInitializeHook = (_) async {};

      await http.runWithClient(() async {
        await MediaHubApi.instance.playInfo('tx', '1', ep: 1, forceDirect: true);
      }, () => client);

      await tester.pumpWidget(MaterialApp(
        home: PlayerPage(
          url: 'https://example.test/v.m3u8',
          title: '线路',
          sourceName: '测试源',
          src: 'tx',
          id: '1',
          route: 'proxy',
          controller: _fakeCtrl(),
        ),
      ));
      await tester.pump();
      // 不再永远显示「自动」
      expect(find.textContaining('线路 · NAS 代理'), findsOneWidget);
      expect(find.textContaining('自动'), findsNothing);
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('player-route-pill')));
      await tester.pumpAndSettle();
      expect(find.text('播放线路'), findsOneWidget);
      expect(find.text('自动（推荐）'), findsOneWidget);
      expect(find.text('直连 CDN'), findsOneWidget);
      expect(find.text('客户端直连'), findsOneWidget);
      expect(find.text('NAS 代理'), findsOneWidget);
      // 当前未设置手动偏好 → 勾在「自动」
      expect(
        find.descendant(of: find.byKey(const ValueKey('route-opt-auto')), matching: find.byIcon(Icons.check_rounded)),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('route-opt-direct')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await RoutePrefs.manualVideo('tx'), 'direct');
      expect(find.textContaining('线路 · 直连 CDN'), findsOneWidget);

      // 再次打开：勾在当前选中的「直连」
      await tester.tap(find.byKey(const ValueKey('player-route-pill')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: find.byKey(const ValueKey('route-opt-direct')), matching: find.byIcon(Icons.check_rounded)),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('手动换线失败：恢复上一线路与偏好并提示', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final client = _playClient(route: 'proxy');
      PlayerPage.debugControllerFactory = (_, __, ___) => _fakeCtrl();
      PlayerPage.debugInitializeHook = (_) async => throw StateError('init failed');

      await http.runWithClient(() async {
        await MediaHubApi.instance.playInfo('tx', '1', ep: 1, forceProxy: true);
      }, () => client);

      await tester.pumpWidget(MaterialApp(
        home: PlayerPage(
          url: 'https://example.test/v.m3u8',
          title: '线路回退',
          sourceName: '测试源',
          src: 'tx',
          id: '1',
          route: 'direct',
          controller: _fakeCtrl(),
        ),
      ));
      await tester.pump();
      expect(find.textContaining('线路 · 直连'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('player-route-pill')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('route-opt-proxy')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await RoutePrefs.manualVideo('tx'), isNot('proxy'), reason: '失败回退，不写死错误偏好');
      expect(find.textContaining('线路 · 直连'), findsOneWidget);
      expect(find.textContaining('线路切换失败'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });
  });

  group('v4.4 图文列表列数', () {
    testWidgets('图文列表为 2 列', (tester) async {
      final client = MockClient((req) async {
        if (req.url.path == '/api/agg/filters') return _json({'sources': const []});
        if (req.url.path == '/api/agg/list') {
          return _json({
            'items': [
              for (var i = 0; i < 6; i++) {'id': '$i', 'title': '图文$i', 'src': 'cpt', 'cover': '', 'type': 'image'}
            ],
            'has_more': false,
          });
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: AggListPage(kind: 'images')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
      }, () => client);
      final grid = tester.widget<GridView>(find.byType(GridView));
      final delegate = grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(delegate.crossAxisCount, 2);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('v4.4 cpt 详情图集滚动到底自动加载', () {
    testWidgets('滚动到底自动展开下一批，保留分批渲染，无手动按钮', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final imgs = [for (var i = 0; i < 60; i++) 'https://cdn.test/$i.jpg'];
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/detail') {
          return _json({'id': '77', 'title': '图集', 'imgs': imgs, 'playable': false});
        }
        return _json({});
      });
      final cpt = sources.firstWhere((s) => s.key == 'cpt');
      await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: DetailPage(source: cpt, item: const MediaItem(id: '77', title: '图集', cover: '', src: 'cpt', type: 'image'))));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('detail-img-23')), findsOneWidget);
      expect(find.byKey(const ValueKey('detail-img-24')), findsNothing, reason: '初始只渲染第一批 24 张');

      // 滚到底 → 自动加载下一批（一次只加 24）
      await tester.drag(find.byType(ListView).first, const Offset(0, -4000));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('detail-img-47')), findsOneWidget, reason: '滚动到底自动展开第二批');
      expect(find.byKey(const ValueKey('detail-img-48')), findsNothing, reason: '仍保留分批渲染，不一次性全载');

      await tester.drag(find.byType(ListView).first, const Offset(0, -4000));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('detail-img-59')), findsOneWidget);
      expect(find.byKey(const ValueKey('detail-img-progress')), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: false);
  });

  group('v4.4 离开推荐流暂停播放', () {
    testWidgets('切到其他底栏 tab / 应用进后台暂停，返回后按需恢复', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final created = <MhVideoController>[];
      GlobalFeedPage.debugControllerFactory = (_, __) {
        final c = _fakeCtrl(posSec: 0, playing: false);
        created.add(c);
        return c;
      };
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/rec/feed') {
          return _json({
            'items': [
              {'id': '1', 'title': '推荐视频', 'src': 'tx', 'type': 'video', 'cover': ''}
            ]
          });
        }
        if (p == '/api/s/detail') {
          return _json({'id': '1', 'title': '推荐视频', 'playable': true});
        }
        if (p == '/api/s/m3u8') return _playInfoResp('direct', 'https://cdn.test/a.m3u8');
        return _json({});
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(seconds: 3)); // 让竞速保险 timer 过期
        expect(created, isNotEmpty);
        expect(created.any((c) => c.value.isPlaying), isTrue, reason: '进入推荐流自动播放');

        // 切到其他底栏 tab：active=false
        await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage(active: false)));
        await tester.pump();
        expect(created.every((c) => !c.value.isPlaying), isTrue, reason: '切走底栏必须暂停');

        // 回到推荐流：恢复播放
        await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage(active: true)));
        await tester.pump();
        expect(created.any((c) => c.value.isPlaying), isTrue, reason: '回到推荐流按需恢复');

        // 应用进后台：暂停；回前台恢复
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(created.every((c) => !c.value.isPlaying), isTrue, reason: '应用后台必须暂停');
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(created.any((c) => c.value.isPlaying), isTrue, reason: '回前台恢复');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('v4.4 详情页点播放立即打开播放器', () {
    testWidgets('点击后立即 push PlayerPage，解析在播放器内 loading 态完成', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      PlayerPage.debugControllerFactory = (_, __, ___) => _fakeCtrl(posSec: 0);
      PlayerPage.debugInitializeHook = (_) async {};
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') {
          return _json({
            'id': '9001',
            'title': '即时打开',
            'playable': true,
            'eps': [
              {'id': 'a', 'ep': 1, 'title': '第 1 集'}
            ],
          });
        }
        if (p == '/api/s/m3u8') {
          await Future<void>.delayed(const Duration(milliseconds: 400));
          return _playInfoResp('direct', 'https://cdn.test/lazy.m3u8');
        }
        return _json({});
      });
      final cpt = sources.firstWhere((s) => s.key == 'cpt');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: DetailPage(source: cpt, item: const MediaItem(id: '9001', title: '即时打开', cover: '', src: 'cpt', type: 'image'))));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.text('立即播放'), findsOneWidget);

        tester.widget<FilledButton>(find.widgetWithText(FilledButton, '立即播放')).onPressed!();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        // playInfo 还在路上，但播放器已经进入：不再 await 解析结果才跳转
        expect(find.byType(PlayerPage), findsOneWidget);
        expect(find.byKey(const ValueKey('player-resolving')), findsOneWidget);

        await tester.pump(const Duration(milliseconds: 450));
        await tester.pump();
        expect(find.byKey(const ValueKey('player-resolving')), findsNothing, reason: '解析完成后进入播放');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });
  });

  group('v4.4 切集过渡与失败恢复', () {
    testWidgets('切集立即显示集号 loading，旧集画面/集号保留到新集 ready', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final ep1 = _fakeCtrl();
      final ep2 = _fakeCtrl(posSec: 0);
      final ready = Completer<void>();
      PlayerPage.debugControllerFactory = (_, __, ___) => ep2;
      PlayerPage.debugInitializeHook = (_) => ready.future;
      final client = _playClient(route: 'direct');
      const eps = [Episode(id: 'a', ep: 1, title: '第 1 集'), Episode(id: 'b', ep: 2, title: '第 2 集')];
      await http.runWithClient(() async {
        await MediaHubApi.instance.playInfo('tx', '1', ep: 2, epid: 'b');
      }, () => client);

      await tester.pumpWidget(MaterialApp(
        home: PlayerPage(
          url: 'https://example.test/v.m3u8',
          title: '切集',
          sourceName: '测试源',
          src: 'tx',
          id: '1',
          episodes: eps,
          controller: ep1,
        ),
      ));
      await tester.pump();
      expect(find.text('选集 1/2'), findsOneWidget);

      await tester.tap(find.text('下一集'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      expect(find.byKey(const ValueKey('player-ep-loading')), findsOneWidget);
      expect(find.textContaining('正在加载第 2 集'), findsOneWidget);
      // 旧集仍保留（未 ready 不替换）
      expect(find.text('选集 1/2'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      ready.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('player-ep-loading')), findsNothing);
      expect(find.text('选集 2/2'), findsOneWidget);

      await tester.pump(const Duration(seconds: 3));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('切集失败恢复上一集并提示', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final ep1 = _fakeCtrl();
      final ep2 = _fakeCtrl(posSec: 0);
      PlayerPage.debugControllerFactory = (_, __, ___) => ep2;
      PlayerPage.debugInitializeHook = (_) async => throw StateError('ep2 init failed');
      final client = _playClient(route: 'direct');
      const eps = [Episode(id: 'a', ep: 1, title: '第 1 集'), Episode(id: 'b', ep: 2, title: '第 2 集')];
      await http.runWithClient(() async {
        await MediaHubApi.instance.playInfo('tx', '1', ep: 2, epid: 'b');
      }, () => client);

      await tester.pumpWidget(MaterialApp(
        home: PlayerPage(
          url: 'https://example.test/v.m3u8',
          title: '切集失败',
          sourceName: '测试源',
          src: 'tx',
          id: '1',
          episodes: eps,
          controller: ep1,
        ),
      ));
      await tester.pump();
      await tester.tap(find.text('下一集'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const ValueKey('player-ep-loading')), findsNothing);
      expect(find.text('选集 1/2'), findsOneWidget);
      expect(find.textContaining('切换失败'), findsOneWidget);
      expect(find.textContaining('已恢复第 1 集'), findsOneWidget);
      expect(ep1.value.isPlaying, isTrue, reason: '失败后恢复上一集播放');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });
  });
}
