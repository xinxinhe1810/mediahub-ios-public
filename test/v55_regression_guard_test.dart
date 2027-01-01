import 'dart:convert';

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
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/screens/source_workspace.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';

/// v5.5 回归保险丝：覆盖 P0/P1/P2 中 v5.2/v5.4 尚未锁死的修复点。
/// - P0 草榴内嵌直链下载 → /api/s/dl_url（不再把直链当 ep id 传 /api/s/download）
/// - P0 单源页：dy 推荐流单次请求、rec 空结果回退空 kind、tx 无 eps 默认第 1 集可播
/// - P0 DyFeedPage 双击喜欢 tasteSet 用外层 source.key
/// - P2 DetailPage initialEp 定位/回退、imgs_meta 外链与子详情、98 帖写观看记录、
///      收藏页 /v/98t url 与 url 优先级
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
  c.value.position = const Duration(seconds: 30);
  c.value.size = const Size(1280, 720);
  return c;
}

void _setPhone(WidgetTester tester) {
  tester.view.physicalSize = const Size(375, 812);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

List<Map<String, dynamic>> _postBodies(List<Map<String, dynamic>> log, String path) =>
    log.where((e) => e['path'] == path).map((e) => (e['body'] as Map).cast<String, dynamic>()).toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackSettings.resetForTest();
    RoutePrefs.clearMemoryCache();
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    UiLayout.resetForTest();
    DetailPage.debugWarmHook = null;
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
  });

  tearDown(() {
    DetailPage.debugWarmHook = null;
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
  });

  group('v5.5 P0 草榴内嵌直链下载', () {
    testWidgets('直链下载走 /api/s/dl_url（带 url/title/name），不发 /api/s/download', (tester) async {
      _setPhone(tester);
      final log = <Map<String, dynamic>>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (req.method == 'POST') {
          log.add({
            'path': p,
            'body': req.body.isEmpty ? <String, dynamic>{} : jsonDecode(req.body),
          });
        }
        if (p == '/api/s/detail') {
          return _json({
            'id': 't7565938',
            'title': '草榴视频帖',
            'playable': true,
            'eps': [],
            'imgs': ['https://cdn.test/poster.jpg'],
            'media': [
              {'kind': 'video', 'url': 'https://cdn.test/embed/a.mp4?sign=1'},
            ],
          });
        }
        if (p == '/api/s/dl_url') return _json({'ok': true});
        if (p == '/api/s/download') return _json({'ok': true});
        if (p == '/api/s/m3u8') return _json({'url': 'https://cdn.test/proxy.m3u8', 'route': 'proxy'});
        if (p == '/api/sub/list' || p == '/api/follow/author/list') return _json([]);
        if (p == '/api/s/done_eps') return _json({'eps': []});
        return _json({});
      });
      final caoliu = sources.firstWhere((s) => s.key == 'caoliu');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(
            source: caoliu,
            item: const MediaItem(id: 't7565938', title: '草榴视频帖', cover: '', src: 'caoliu'),
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('共 1 集'), findsOneWidget, reason: 'media 里的视频构造成 1 集');

        await tester.ensureVisible(find.text('下载'));
        await tester.pump();
        await tester.tap(find.text('下载'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
      }, () => client);

      final dlUrls = _postBodies(log, '/api/s/dl_url');
      expect(dlUrls.length, 1, reason: '直链下载必须调用 /api/s/dl_url');
      expect(dlUrls.first['url'], 'https://cdn.test/embed/a.mp4?sign=1');
      expect(dlUrls.first['title'], '草榴视频帖');
      expect(dlUrls.first['name'], 'a.mp4', reason: '文件名取 URL 最后一段（忽略查询参数）');
      expect(_postBodies(log, '/api/s/download'), isEmpty,
          reason: '直链不得当 ep id 发给 /api/s/download；已发：${_postBodies(log, '/api/s/download')}');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });
  });

  group('v5.5 P0 单源页与推荐流', () {
    testWidgets('DyFeedPage 双击喜欢：列表项无 src 时 tasteSet 用 source.key', (tester) async {
      _setPhone(tester);
      final log = <Map<String, dynamic>>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (req.method == 'POST') {
          log.add({
            'path': p,
            'body': req.body.isEmpty ? <String, dynamic>{} : jsonDecode(req.body),
          });
        }
        if (p == '/api/s/detail') {
          return _json({'id': 'v1', 'title': '流视频', 'playable': false});
        }
        if (p == '/api/s/m3u8') return _json({'url': 'https://cdn.test/x.m3u8', 'route': 'proxy'});
        if (p == '/api/taste/set') return _json({'v': 'like'});
        return _json({});
      });
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: DyFeedPage(
              source: tx,
              items: const [MediaItem(id: 'v1', title: '流视频', cover: '')],
              initialIndex: 0,
              embedded: true,
            ),
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        // 双击点赞
        final center = tester.getCenter(find.byType(DyFeedPage));
        await tester.tapAt(center);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tapAt(center);
        await tester.pump(const Duration(milliseconds: 350));
      }, () => client);

      final tastes = _postBodies(log, '/api/taste/set');
      expect(tastes, isNotEmpty, reason: '双击应触发喜欢上报');
      expect(tastes.first['src'], 'tx', reason: '列表项无 src 时必须回退到外层 source.key');
      expect(tastes.first['vid'], 'v1');
      expect(tastes.first['verdict'], 'like');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('dy 推荐流有数据时只请求一次 /api/s/list（kind=""），不重复请求', (tester) async {
      _setPhone(tester);
      final kinds = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/list') {
          kinds.add(req.url.queryParameters['kind'] ?? '');
          return _json({
            'items': [
              {'id': 'dy1', 'title': '抖阴视频', 'cover': '/api/dy/cover?id=dy1'},
            ],
            'has_more': false,
          });
        }
        if (p == '/api/s/detail') return _json({'id': 'dy1', 'title': '抖阴视频', 'playable': false});
        if (p == '/api/s/m3u8') return _json({'url': 'https://cdn.test/x.m3u8', 'route': 'proxy'});
        return _json({});
      });
      final dy = sources.firstWhere((s) => s.key == 'dy');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: dy, onOpenSwitcher: () {})));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('抖阴视频'), findsOneWidget);
      }, () => client);

      expect(kinds, [''], reason: 'dy 推荐直接发空 kind，有数据后不得再补发一次');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('推荐 tab 空结果回退 kind=""：rec 空 → 用空 kind 再取一次并展示', (tester) async {
      _setPhone(tester);
      final kinds = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/list') {
          final k = req.url.queryParameters['kind'] ?? '';
          kinds.add(k);
          if (k == 'rec') return _json({'items': const [], 'has_more': false});
          return _json({
            'items': [
              {'id': 'tx1', 'title': '回退拿到的视频', 'cover': '/api/tx/cover?id=tx1'},
            ],
            'has_more': false,
          });
        }
        if (p == '/api/s/detail') return _json({'id': 'tx1', 'title': '回退拿到的视频', 'playable': false});
        if (p == '/api/s/m3u8') return _json({'url': 'https://cdn.test/x.m3u8', 'route': 'proxy'});
        return _json({});
      });
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('回退拿到的视频'), findsOneWidget);
      }, () => client);

      expect(kinds, ['rec', ''], reason: 'rec 空后只用空 kind 回退一次');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('tx 详情无 eps：MediaDetail 默认第 1 集，DetailPage 可直接进播放器', (tester) async {
      _setPhone(tester);
      DetailPage.debugWarmHook = (info) async {};
      PlayerPage.debugControllerFactory = (_, __, ___) => _fakeCtrl();
      PlayerPage.debugInitializeHook = (_) async {};
      final m3u8Hits = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') {
          expect(req.url.queryParameters['src'], 'tx');
          return _json({
            'id': '36560',
            'title': '糖心无eps',
            'playable': true,
            'm3u8': 'https://cdn.test/index.m3u8',
            'cover': '/api/tx/cover?id=36560',
          });
        }
        if (p == '/api/s/m3u8') {
          m3u8Hits.add('${req.url.queryParameters['src']}/${req.url.queryParameters['id']}/${req.url.queryParameters['ep']}');
          return _json({'url': 'https://cdn.test/resolved.m3u8', 'route': 'proxy'});
        }
        if (p == '/api/sub/list' || p == '/api/follow/author/list') return _json([]);
        if (p == '/api/s/done_eps') return _json({'eps': []});
        return _json({});
      });
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(
            source: tx,
            item: const MediaItem(id: '36560', title: '糖心无eps', cover: '', src: 'tx'),
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('共 1 集'), findsOneWidget, reason: '无 eps 时构造默认 1 集');
        expect(find.text('第 1 集'), findsOneWidget);
        expect(find.text('立即播放'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('detail-play-overlay')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.byType(PlayerPage), findsOneWidget);
        final page = tester.widget<PlayerPage>(find.byType(PlayerPage));
        expect(page.initialEp, 1);
        expect(page.episodes.length, 1);
        expect(page.url, 'https://cdn.test/resolved.m3u8');
        expect(m3u8Hits.any((h) => h == 'tx/36560/1'), isTrue, reason: '预热按 ep=1 解析: $m3u8Hits');
      }, () => client);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });
  });

  group('v5.5 P2 详情 initialEp 定位', () {
    Future<List<Map<String, dynamic>>> pumpDetail(
      WidgetTester tester, {
      required int initialEp,
    }) async {
      _setPhone(tester);
      DetailPage.debugWarmHook = (info) async {};
      PlayerPage.debugControllerFactory = (_, __, ___) => _fakeCtrl();
      PlayerPage.debugInitializeHook = (_) async {};
      final posts = <Map<String, dynamic>>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') {
          return _json({
            'id': '4826',
            'title': '带集数短剧',
            'playable': true,
            'eps': [
              {'ep': 1, 'id': 1},
              {'ep': 2, 'id': 2},
              {'ep': 3, 'id': 3},
              {'ep': 4, 'id': 4},
            ],
          });
        }
        if (p == '/api/history' && req.method == 'POST') {
          posts.add((jsonDecode(req.body) as Map).cast<String, dynamic>());
          return _json({'ok': true});
        }
        if (p == '/api/s/m3u8') return _json({'url': 'https://cdn.test/x.m3u8', 'route': 'proxy'});
        if (p == '/api/sub/list' || p == '/api/follow/author/list') return _json([]);
        if (p == '/api/s/done_eps') return _json({'eps': []});
        return _json({});
      });
      final yg = sources.firstWhere((s) => s.key == 'yg');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(
            key: ValueKey('detail-ep-$initialEp'),
            source: yg,
            item: const MediaItem(id: '4826', title: '带集数短剧', cover: '', src: 'yg'),
            initialEp: initialEp,
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
      }, () => client);
      return posts;
    }

    testWidgets('initialEp=3：详情返回后定位第 3 集，历史记 ep=3，播放进第 3 集', (tester) async {
      final posts = await pumpDetail(tester, initialEp: 3);
      expect(posts, isNotEmpty);
      expect(posts.first['ep'], 3, reason: '详情加载后 _curEp 应定位到 3');
      await tester.tap(find.byKey(const ValueKey('detail-play-overlay')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byType(PlayerPage), findsOneWidget);
      expect(tester.widget<PlayerPage>(find.byType(PlayerPage)).initialEp, 3);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('initialEp=99 不存在：回退第 1 集（历史 ep=1，播放 ep=1）', (tester) async {
      final posts = await pumpDetail(tester, initialEp: 99);
      expect(posts, isNotEmpty);
      expect(posts.first['ep'], 1, reason: '不存在的集号必须回退 1');
      await tester.tap(find.byKey(const ValueKey('detail-play-overlay')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byType(PlayerPage), findsOneWidget);
      expect(tester.widget<PlayerPage>(find.byType(PlayerPage)).initialEp, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });
  });

  group('v5.5 P2 detail imgs_meta 外链/子详情', () {
    testWidgets('仅 link 点「详情 ›」走外链不跳详情；有 vid 进子详情', (tester) async {
      _setPhone(tester);
      final launched = <String>[];
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'launch') {
          launched.add('${(call.arguments as Map)['url']}');
          return true;
        }
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));

      final detailHits = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') {
          final src = req.url.queryParameters['src'] ?? '';
          final id = req.url.queryParameters['id'] ?? '';
          detailHits.add('$src/$id');
          if (id == 'post1') {
            return _json({
              'id': 'post1',
              'title': '图文帖子',
              'playable': false,
              'imgs': ['https://cdn.test/1.jpg', 'https://cdn.test/2.jpg'],
              'imgs_meta': [
                {'link': 'https://src.test/p/1'},
                {'vid': 'abc123'},
              ],
            });
          }
          return _json({
            'id': id,
            'title': '子详情 $id',
            'playable': false,
            'imgs': ['https://cdn.test/sub.jpg'],
          });
        }
        if (p == '/api/sub/list' || p == '/api/follow/author/list') return _json([]);
        if (p == '/api/s/done_eps') return _json({'eps': []});
        return _json({});
      });
      final mds = sources.firstWhere((s) => s.key == 'mds');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(
            source: mds,
            item: const MediaItem(id: 'post1', title: '图文帖子', cover: '', src: 'mds'),
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('详情 ›'), findsNWidgets(2));

        await tester.ensureVisible(find.text('详情 ›').first);
        await tester.pump();
        await tester.tap(find.text('详情 ›').first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(launched, ['https://src.test/p/1'], reason: '仅有 link 时必须走系统外链');
        expect(find.byType(DetailPage), findsOneWidget, reason: '外链不应进入新详情页');
        expect(detailHits.where((h) => h.startsWith('mds/') && h != 'mds/post1'), isEmpty);

        await tester.ensureVisible(find.text('详情 ›').last);
        await tester.pump();
        await tester.tap(find.text('详情 ›').last);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(DetailPage), findsNWidgets(2), reason: '有 vid 时进入子详情');
        final child = tester.widgetList<DetailPage>(find.byType(DetailPage)).last;
        expect(child.item.id, 'abc123');
        expect(child.source.key, 'mds');
        expect(detailHits.contains('mds/abc123'), isTrue);
      }, () => client);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });
  });

  group('v5.5 P2 98 帖写观看记录', () {
    testWidgets('Thread98Page 加载成功后 historyAdd(src=98t, kind=post, id=tid)', (tester) async {
      _setPhone(tester);
      final posts = <Map<String, dynamic>>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/98t/thread') {
          return _json({
            'tid': '4011041',
            'title': '帖子真标题',
            'imgs': ['https://cdn.test/first.jpg', 'https://cdn.test/second.jpg'],
            'videos': [],
            'magnets': [],
          });
        }
        if (p == '/api/history' && req.method == 'POST') {
          posts.add((jsonDecode(req.body) as Map).cast<String, dynamic>());
          return _json({'ok': true});
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(
          home: Thread98Page(tid: '4011041', title: '列表标题'),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        await tester.pump(const Duration(milliseconds: 80));
      }, () => client);

      expect(posts.length, 1, reason: '加载成功只写一次观看记录');
      expect(posts.first['src'], '98t');
      expect(posts.first['id'], '4011041');
      expect(posts.first['kind'], 'post');
      expect(posts.first['title'], '帖子真标题');
      expect(posts.first['cover'], 'https://cdn.test/first.jpg');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.5 P2 收藏页 url 路由', () {
    testWidgets('/v/98t/... 进帖子页、url 优先于 src、/v/yg/4826?ep=3 传 initialEp', (tester) async {
      _setPhone(tester);
      final likes = [
        {
          'src': '98t', 'id': '4100001', 'title': 'V路径帖子', 'kind': 'post',
          'cover': '', 'url': '/v/98t/4100001',
        },
        {
          'src': 'yg', 'id': '4826', 'title': 'url优先视频', 'kind': 'video',
          'cover': '', 'url': '/v/98t/4200002',
        },
        {
          'src': 'yg', 'id': '4826', 'title': '带集数视频', 'kind': 'video',
          'cover': '', 'url': '/v/yg/4826?ep=3', 'ep': 1,
        },
      ];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/taste/list') return _json({'total': likes.length, 'items': likes});
        if (p == '/api/98t/thread') {
          return _json({'tid': req.url.queryParameters['tid'], 'title': '帖子', 'imgs': [], 'floors': []});
        }
        if (p == '/api/s/detail') {
          return _json({
            'id': '4826',
            'title': '带集数视频',
            'playable': true,
            'eps': [
              {'ep': 1, 'id': 1}, {'ep': 2, 'id': 2}, {'ep': 3, 'id': 3},
            ],
          });
        }
        if (p == '/api/s/m3u8') return _json({'url': 'https://cdn.test/x.m3u8', 'route': 'proxy'});
        if (p == '/api/history' && req.method == 'POST') return _json({'ok': true});
        if (p == '/api/sub/list' || p == '/api/follow/author/list') return _json([]);
        if (p == '/api/s/done_eps') return _json({'eps': []});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: FavoritesPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        await tester.tap(find.text('V路径帖子'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(Thread98Page), findsOneWidget, reason: '/v/98t/... 必须进帖子页');
        expect(tester.widget<Thread98Page>(find.byType(Thread98Page)).tid, '4100001');
        Navigator.of(tester.element(find.byType(FavoritesPage))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        await tester.tap(find.text('url优先视频'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(Thread98Page), findsOneWidget, reason: '有 url 字段时优先按 url 跳（src=yg 也要进帖子页）');
        expect(tester.widget<Thread98Page>(find.byType(Thread98Page)).tid, '4200002');
        Navigator.of(tester.element(find.byType(FavoritesPage))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        await tester.tap(find.text('带集数视频'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.byType(DetailPage), findsOneWidget);
        final detail = tester.widget<DetailPage>(find.byType(DetailPage));
        expect(detail.source.key, 'yg');
        expect(detail.item.id, '4826');
        expect(detail.initialEp, 3, reason: '/v/yg/4826?ep=3 的 ep 要传给详情页');
      }, () => client);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });
  });
}
