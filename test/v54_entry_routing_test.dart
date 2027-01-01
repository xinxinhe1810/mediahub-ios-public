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
import 'package:mediahub_app/screens/agg_search_page.dart';
import 'package:mediahub_app/screens/author_gallery_pages.dart';
import 'package:mediahub_app/screens/board98_page.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/screens/dy_feed_page.dart';
import 'package:mediahub_app/screens/history_page.dart';
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/screens/search_page.dart';
import 'package:mediahub_app/screens/source_workspace.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/widgets/media_card.dart';
import 'package:mediahub_app/widgets/route_image.dart';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackSettings.resetForTest();
    RoutePrefs.clearMemoryCache();
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    DetailPage.debugWarmHook = null;
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
  });

  tearDown(() {
    DetailPage.debugWarmHook = null;
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
  });

  group('v5.4 内嵌直链视频（caoliu 等 media.kind=video）', () {
    test('MediaDetail 把 media 视频构造为带 directUrl 的集；play_url/video_url 也识别', () {
      final d = MediaDetail.fromJson({
        'id': 't7565938',
        'title': '草榴视频帖',
        'playable': true,
        'eps': [],
        'media': [
          {'kind': 'video', 'url': 'https://cdn.test/a.mp4'},
          {'kind': 'video', 'url': 'https://cdn.test/b.mp4'},
          {'kind': 'image', 'url': 'https://cdn.test/a.jpg'},
        ],
      });
      expect(d.eps.length, 2);
      expect(d.eps[0].directUrl, 'https://cdn.test/a.mp4');
      expect(d.eps[1].directUrl, 'https://cdn.test/b.mp4');

      final soul = MediaDetail.fromJson({
        'id': 'X1',
        'title': 'soul',
        'playable': true,
        'media': [
          {'kind': 'video', 'url': 'https://cdn.test/poster.jpg', 'video_url': 'https://cdn.test/v1.mp4'},
          {'kind': 'video', 'url': 'https://cdn.test/poster2.jpg', 'play_url': 'https://cdn.test/v2.mp4'},
        ],
      });
      expect(soul.eps.map((e) => e.directUrl).toList(), ['https://cdn.test/v1.mp4', 'https://cdn.test/v2.mp4']);

      final ep = Episode.fromJson({'id': '1', 'ep': 1, 'play_url': 'https://cdn.test/e.mp4'});
      expect(ep.directUrl, 'https://cdn.test/e.mp4');
    });

    testWidgets('详情页点播放：直连 caoliu 内嵌 mp4，不发 /api/s/m3u8 请求', (tester) async {
      _setPhone(tester);
      var m3u8Hits = 0;
      var warmCalls = 0;
      DetailPage.debugWarmHook = (info) async => warmCalls++;
      PlayerPage.debugControllerFactory = (_, __, ___) => _fakeCtrl();
      PlayerPage.debugInitializeHook = (_) async {};
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') {
          expect(req.url.queryParameters['src'], 'caoliu');
          return _json({
            'id': 't7565938',
            'title': '草榴视频帖',
            'cover': '/api/caoliu/cover?vid=t7565938',
            'playable': true,
            'eps': [],
            'imgs': ['https://cdn.test/x.jpg'],
            'media': [
              {'kind': 'video', 'url': 'https://cdn.test/a.mp4'},
              {'kind': 'video', 'url': 'https://cdn.test/b.mp4'},
            ],
          });
        }
        if (p == '/api/s/m3u8') {
          m3u8Hits++;
          return _json({'url': 'https://cdn.test/proxy.m3u8', 'route': 'proxy'});
        }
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
        // 直链内容不预热（不发 m3u8），选集已从 media 构造
        expect(m3u8Hits, 0, reason: '直链内容不请求 /api/s/m3u8');
        expect(warmCalls, 0);
        expect(find.text('共 2 集'), findsOneWidget, reason: 'media 里 2 个视频构造为 2 集');
        expect(find.text('立即播放'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('detail-play-overlay')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.byType(PlayerPage), findsOneWidget);
        final page = tester.widget<PlayerPage>(find.byType(PlayerPage));
        expect(page.url, 'https://cdn.test/a.mp4', reason: '播放器直接用内嵌 mp4 直链');
        expect(page.episodes.length, 2);
        expect(m3u8Hits, 0, reason: '播放仍不走 /api/s/m3u8');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('播放器切集：下一集带 directUrl 时不走 playInfo', (tester) async {
      _setPhone(tester);
      final urls = <String>[];
      var m3u8Hits = 0;
      PlayerPage.debugControllerFactory = (url, __, ___) {
        urls.add(url);
        return _fakeCtrl();
      };
      PlayerPage.debugInitializeHook = (_) async {};
      final ep1 = _fakeCtrl();
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/m3u8') m3u8Hits++;
        return _json({'url': 'https://cdn.test/proxy.m3u8', 'route': 'proxy'});
      });
      const eps = [
        Episode(id: 'a', ep: 1, title: '第 1 集', directUrl: 'https://cdn.test/a.mp4'),
        Episode(id: 'b', ep: 2, title: '第 2 集', directUrl: 'https://cdn.test/b.mp4'),
      ];
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: PlayerPage(
            url: 'https://cdn.test/a.mp4',
            title: '直链切集',
            sourceName: '草榴',
            src: 'caoliu',
            id: 't1',
            episodes: eps,
            controller: ep1,
          ),
        ));
        await tester.pump();
        await tester.tap(find.text('下一集'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.text('选集 2/2'), findsOneWidget);
        expect(m3u8Hits, 0, reason: '切集直接用 directUrl');
        expect(urls.contains('https://cdn.test/b.mp4'), isTrue, reason: '新集控制器使用内嵌 mp4');
        expect(urls.any((u) => u.contains('/api/s/m3u8')), isFalse);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });
  });

  group('v5.4 观看记录跳转', () {
    testWidgets('98t/t98 → Thread98Page；gal → GalleryDetailPage；普通源 → DetailPage', (tester) async {
      _setPhone(tester);
      final detailHits = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/history') {
          return _json({
            'total': 4,
            'items': [
              {'src': '98t', 'id': '4011041', 'title': '98堂帖子', 'cover': '', 'ep': 1, 'kind': '', 'ts': 1798791106},
              {'src': 't98', 'id': '4025731', 'title': '别名帖子', 'cover': '', 'ep': 1, 'kind': '', 'ts': 1798791105},
              {'src': 'gal', 'id': '4937', 'title': '图集A', 'cover': '', 'ep': 1, 'kind': '', 'ts': 1798791104},
              {'src': 'yg', 'id': '4826', 'title': '短剧A', 'cover': '', 'ep': 1, 'kind': 'video', 'ts': 1798791103},
            ],
          });
        }
        if (p == '/api/98t/thread') {
          return _json({'tid': req.url.queryParameters['tid'], 'title': '帖子', 'imgs': [], 'videos': [], 'magnets': []});
        }
        if (p == '/api/gal/list') {
          return _json([
            {'id': 4937, 'name': '图集A', 'count': 5},
          ]);
        }
        if (p == '/api/s/detail') {
          detailHits.add('${req.url.queryParameters['src']}/${req.url.queryParameters['id']}');
          return _json({'id': '4826', 'title': '短剧A', 'playable': true, 'eps': [
            {'ep': 1, 'id': 1}
          ]});
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: HistoryPage(clock: () => DateTime(2027, 1, 1, 12))));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        await tester.tap(find.text('98堂帖子'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.byType(Thread98Page), findsOneWidget, reason: '98t 历史必须进帖子页');
        expect(find.byType(DetailPage), findsNothing);
        Navigator.of(tester.element(find.byType(HistoryPage))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        await tester.tap(find.text('别名帖子'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.byType(Thread98Page), findsOneWidget, reason: 't98 别名也要归一进帖子页');
        Navigator.of(tester.element(find.byType(HistoryPage))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        await tester.tap(find.text('图集A'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(GalleryDetailPage), findsOneWidget, reason: 'gal 历史进图集详情而不是 /api/s/detail');
        expect(detailHits.any((h) => h.startsWith('gal/')), isFalse);
        Navigator.of(tester.element(find.byType(HistoryPage))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        await tester.tap(find.text('短剧A'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(DetailPage), findsOneWidget);
        expect(detailHits.contains('yg/4826'), isTrue, reason: '普通源按 src/id 请求详情');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.4 搜索 98堂路由', () {
    testWidgets('SearchPage：t98 源搜到的结果归一为 98t 并进 Thread98Page', (tester) async {
      _setPhone(tester);
      final searched = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/search/sources') {
          return _json({
            'sources': [
              {'key': 't98', 'name': '98堂'}
            ]
          });
        }
        if (p == '/api/s/search') {
          searched.add('${req.url.queryParameters['src']}');
          if (req.url.queryParameters['src'] == '98t' || req.url.queryParameters['src'] == 't98') {
            return _json([
              {'id': '4026833', 'title': '98堂搜索结果', 'cover': '', 'src': 't98', 'type': 'article'},
            ]);
          }
          return _json([]);
        }
        if (p == '/api/98t/thread') {
          return _json({'tid': req.url.queryParameters['tid'], 'title': '帖子', 'imgs': [], 'videos': [], 'magnets': []});
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: SearchPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.enterText(find.byType(TextField).first, '公公');
        await tester.tap(find.text('搜索'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(searched, contains('98t'), reason: '98堂搜索统一用 98t 请求（t98 别名结果少且无封面）');
        expect(searched, isNot(contains('t98')));
        final card = tester.widget<MediaCard>(find.byType(MediaCard));
        expect(card.item.src, '98t', reason: 't98 归一为客户端 key 98t');

        await tester.tap(find.text('98堂搜索结果'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.byType(Thread98Page), findsOneWidget, reason: '98堂搜索结果是帖子，进帖子页');
        expect(find.byType(DetailPage), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('AggSearchPage：t98 → Thread98Page；未注册插件源 xxc 不再吞点击', (tester) async {
      _setPhone(tester);
      final detailHits = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/bridge/sources') {
          return _json({
            'plugins': [
              {'key': 't98', 'name': '98堂', 'enabled': true},
              {'key': 'xxc', 'name': 'xxcosplay', 'enabled': true},
            ],
            'native': [],
          });
        }
        if (p == '/api/bridge/start') return _json({'qid': 'q1'});
        if (p == '/api/bridge/poll') {
          return _json({
            'items': [
              {'src': 't98', 'vid': '4026833', 'title': '聚合帖子', 'cover': ''},
              {'src': 'xxc', 'vid': 'album-1', 'title': '聚合相册', 'cover': ''},
            ],
            'rev': 2,
            'done': true,
          });
        }
        if (p == '/api/98t/thread') {
          return _json({'tid': req.url.queryParameters['tid'], 'title': '帖子', 'imgs': [], 'videos': [], 'magnets': []});
        }
        if (p == '/api/s/detail') {
          detailHits.add('${req.url.queryParameters['src']}/${req.url.queryParameters['id']}');
          return _json({'id': 'album-1', 'title': '聚合相册', 'playable': false, 'imgs': ['/a.jpg']});
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: AggSearchPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.enterText(find.byType(TextField).first, 'cos');
        await tester.tap(find.text('搜索'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 800));
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('聚合帖子'), findsOneWidget);
        expect(find.text('聚合相册'), findsOneWidget);

        await tester.tap(find.text('聚合帖子'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.byType(Thread98Page), findsOneWidget, reason: '桥接搜索 t98 结果进帖子页');
        Navigator.of(tester.element(find.byType(AggSearchPage))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        await tester.tap(find.text('聚合相册'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(DetailPage), findsOneWidget, reason: '未注册源也要能进详情，不能 no-op');
        expect(detailHits.contains('xxc/album-1'), isTrue);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.4 单源页入口（tx 推荐流 / cos 图集 / hjw 作者榜）', () {
    testWidgets('SourceWorkspace 回填列表项 src：tx 推荐流封面用 tx 而不是 dy 兜底', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/list') {
          return _json({
            'items': [
              {'id': '36458', 'title': '糖心视频', 'cover': '/api/tx/cover?id=36458'},
            ],
            'has_more': false,
          });
        }
        if (p == '/api/s/detail') return _json({'id': '36458', 'title': '糖心视频', 'playable': false});
        if (p == '/api/s/m3u8') return _json({'url': 'https://cdn.test/x.m3u8', 'route': 'proxy'});
        return _json({});
      });
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        final feed = tester.widget<DyFeedPage>(find.byType(DyFeedPage));
        expect(feed.items.first.src, 'tx', reason: '列表无 src 时必须回填当前源 key');
        final urls = tester.widgetList<RouteImage>(find.byType(RouteImage)).map((e) => e.url).toList();
        expect(urls.any((u) => u.contains('/api/tx/cover?id=36458')), isTrue, reason: '封面走 tx 接口: $urls');
        expect(urls.any((u) => u.contains('/api/dy/cover')), isFalse, reason: '不得再误用 dy 封面接口: $urls');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('dy 推荐 tab：kind=rec 空结果时回退 kind="" 再取，不再整页空白', (tester) async {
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
        expect(kinds.contains(''), isTrue, reason: 'dy 推荐直接发空 kind 并拿到内容');
        expect(kinds.contains('rec'), isFalse, reason: '不得发 rec 导致空列表');
        final feed = tester.widget<DyFeedPage>(find.byType(DyFeedPage));
        expect(feed.items.length, 1);
        expect(feed.items.first.src, 'dy');
        expect(find.text('抖阴视频'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('cos（图集源 ratio=image）推荐 tab 渲染网格而不是视频流', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/list') {
          return _json({
            'items': [
              {'id': 'album-1', 'title': 'cos相册', 'cover': 'https://cdn.test/c.jpg'},
            ],
            'has_more': false,
          });
        }
        if (p == '/api/s/detail') return _json({'id': 'album-1', 'title': 'cos相册', 'playable': false, 'imgs': ['https://cdn.test/c.jpg']});
        return _json({});
      });
      final cos = sources.firstWhere((s) => s.key == 'cos');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: cos, onOpenSwitcher: () {})));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.byType(DyFeedPage), findsNothing, reason: '图集源不能当视频流播放');
        expect(find.byType(MediaCard), findsOneWidget);
        expect(find.text('cos相册'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('hjw 作者榜卡片点击进 AuthorPage（带 authorId），而不是用作者 id 调详情', (tester) async {
      _setPhone(tester);
      final detailHits = <String>[];
      final listKinds = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/list') {
          final kind = req.url.queryParameters['kind'] ?? '';
          listKinds.add(kind);
          if (kind == 'rank') {
            return _json({
              'items': [
                {'id': 94, 'title': '会喷水的亲姐姐', 'cover': '', 'views': '133', 'when': '作品 133', 'author': 1, 'eps': 0},
              ],
              'has_more': false,
            });
          }
          if (kind == 'author') return _json({'items': [], 'has_more': false});
          return _json({
            'items': [
              {'id': '201182', 'title': '海角视频', 'cover': ''},
            ],
            'has_more': false,
          });
        }
        if (p == '/api/s/detail') {
          detailHits.add('${req.url.queryParameters['src']}/${req.url.queryParameters['id']}');
          return _json({'title': '', 'eps': [], 'playable': false});
        }
        return _json({});
      });
      final hjw = sources.firstWhere((s) => s.key == 'hjw');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: hjw, onOpenSwitcher: () {})));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tap(find.byKey(const ValueKey('source-top-tab-rank')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('会喷水的亲姐姐'), findsOneWidget);

        await tester.tap(find.text('会喷水的亲姐姐'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(AuthorPage), findsOneWidget, reason: '作者卡应进作者聚合页');
        expect(find.byType(DetailPage), findsNothing);
        expect(detailHits.any((h) => h == 'hjw/94'), isFalse, reason: '不得用作者 id 请求视频详情');
        expect(listKinds.contains('author'), isTrue, reason: '作者页按 kind=author&id=94 拉作品');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.4 详情页不可播判定', () {
    testWidgets('playable=false 且带 eps 的内容不误标「可播放」，按图集展示', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') {
          return _json({
            'id': 'g1',
            'title': '图集内容',
            'playable': false,
            'imgs': ['https://cdn.test/1.jpg'],
            'eps': [
              {'ep': 1, 'id': 'g1'}
            ],
          });
        }
        return _json({});
      });
      final cos = sources.firstWhere((s) => s.key == 'cos');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(source: cos, item: const MediaItem(id: 'g1', title: '图集内容', cover: '', src: 'cos')),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('图集 1 张'), findsOneWidget);
        expect(find.text('可播放'), findsNothing, reason: '不可播内容不得显示可播放角标');
        expect(find.byKey(const ValueKey('detail-play-btn')), findsNothing, reason: '纯图集不显示播放按钮');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
