import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/main.dart';
import 'package:mediahub_app/models/models.dart';
import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/screens/board98_page.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/screens/dy_feed_page.dart';
import 'package:mediahub_app/screens/favorites_page.dart';
import 'package:mediahub_app/screens/global_feed_page.dart';
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/screens/search_page.dart';
import 'package:mediahub_app/screens/source_workspace.dart';
import 'package:mediahub_app/state/privacy.dart';
import 'package:mediahub_app/widgets/feed_view.dart';
import 'package:mediahub_app/widgets/media_card.dart';
import 'package:mediahub_app/widgets/privacy_eye.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 轻量端到端回归：iOS Simulator / 真机 / flutter test 均可跑。
/// App 内起一个本地 mock HTTP 服务（不依赖家里 NAS，也不把地址写进仓库），
/// 覆盖 5 Tab 导航、全站视频聚合、我的页、隐私蒙眼按钮，
/// 以及单源工作区、详情播放/失败文案、收藏页、搜索等关键链路。
MhVideoController _fakeCtrl() {
  final c = MhVideoController.networkUrl(Uri.parse('https://cdn.invalid/mock.m3u8'));
  c.value.isInitialized = true;
  c.value.isPlaying = true;
  c.value.duration = const Duration(seconds: 100);
  c.value.position = const Duration(seconds: 10);
  c.value.size = const Size(1280, 720);
  return c;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late HttpServer server;
  var tasteItems = <Map<String, dynamic>>[];

  Future<void> handle(HttpRequest req) async {
    final path = req.uri.path;
    final q = req.uri.queryParameters;
    Object? body;
    int status = 200;
    if (path == '/api/s/ui') {
      body = {
        'sources': [
          {
            'key': 'tx',
            'name': '糖心',
            'group': '视频类',
            'layout': 'poster',
            'ratio': 'video',
            'tabs': [
              {'key': 'rec', 'label': '推荐'},
              {'key': 'home', 'label': '首页'},
              {'key': 'tag', 'label': '标签'},
              {'key': 'actor', 'label': '演员'},
              {'key': 'inc', 'label': '最近入库'},
            ],
          },
          {
            'key': 't98',
            'name': '98堂',
            'group': '帖子类',
            'layout': 'forum',
            'ratio': 'thread',
            'tabs': [
              {'key': 'bforum', 'label': '论坛板块'},
              {'key': 'posts', 'label': '帖子'},
            ],
          },
        ],
        'groups': ['视频类', '帖子类'],
      };
    } else if (path == '/api/rec/feed') {
      body = {
        'page': 1,
        'size': 20,
        'items': [
          {'src': 'tx', 'id': '1', 'title': 'Mock 推荐视频', 'cover': '', 'sub': '糖心'},
          {'src': 'tx', 'id': '2', 'title': 'Mock 推荐视频二', 'cover': '', 'sub': '糖心'},
        ],
      };
    } else if (path == '/api/agg/list') {
      final kind = q['kind'];
      body = {
        'kind': kind,
        'page': 1,
        'size': 24,
        'items': [
          {'src': 'tx', 'id': '10', 'title': 'Mock 聚合-$kind', 'cover': '', 'sub': '糖心'},
        ],
        'has_more': false,
      };
    } else if (path == '/api/s/list') {
      // 列表项刻意不带 src：客户端应回填当前源 key。
      body = {
        'items': [
          {'id': '36458', 'title': 'Mock 源视频', 'cover': ''},
          {'id': '36459', 'title': 'Mock 源视频二', 'cover': ''},
        ],
        'has_more': false,
      };
    } else if (path == '/api/s/detail') {
      final src = q['src'] ?? '';
      final id = q['id'] ?? '';
      if (src == 'tx' && id == '36560') {
        // tx 无 eps 但可播：客户端应构造默认第 1 集。
        body = {
          'id': '36560',
          'title': 'Mock 糖心无eps',
          'playable': true,
          'm3u8': 'https://cdn.invalid/mock/tx.m3u8',
          'cover': '',
        };
      } else if (src == 'tx' && (id == '36458' || id == '36459')) {
        body = {'id': id, 'title': 'Mock 源视频', 'playable': false};
      } else if (src == 'yg' && id == '4826') {
        body = {
          'id': '4826',
          'title': 'Mock 喜欢视频',
          'playable': true,
          'eps': [
            {'ep': 1, 'id': 1},
            {'ep': 2, 'id': 2},
            {'ep': 3, 'id': 3},
          ],
        };
      } else if (id == 'fetching-1') {
        body = {
          'id': id,
          'title': '',
          'eps': [],
          'imgs': [],
          'playable': false,
          'reason': 'fetching',
          'fetching': true,
          'retryable': true,
          'transient': true,
          'notice': '正在从源站抓取，请稍后重试',
        };
      } else if (id == 'notfound-1') {
        body = {
          'id': id,
          'title': '',
          'eps': [],
          'imgs': [],
          'playable': false,
          'reason': 'not_found',
          'offline': true,
          'retryable': false,
          'notice': '源站找不到这条内容（可能已下架）',
        };
      } else {
        status = 404;
        body = {'ok': false, 'error': 'mock not found'};
      }
    } else if (path == '/api/s/m3u8') {
      body = {'url': 'https://cdn.invalid/mock/play.m3u8', 'route': 'proxy'};
    } else if (path == '/api/taste/list') {
      body = {'total': tasteItems.length, 'items': tasteItems};
    } else if (path == '/api/search/sources') {
      body = {
        'sources': [
          {'key': 't98', 'name': '98堂'},
          {'key': 'tx', 'name': '糖心'},
        ]
      };
    } else if (path == '/api/s/search') {
      if (q['src'] == 't98' || q['src'] == '98t') {
        body = [
          {'id': '4026833', 'title': 'Mock 98堂帖子', 'cover': '', 'src': 't98', 'type': 'article'},
        ];
      } else {
        body = const [];
      }
    } else if (path == '/api/98t/thread') {
      body = {
        'tid': q['tid'] ?? '',
        'title': 'Mock 98帖子',
        'imgs': [],
        'videos': [],
        'magnets': [],
        'floors': [],
      };
    } else if (path == '/api/sub/list' || path == '/api/follow/author/list' || path == '/api/jobs') {
      body = [];
    } else if (path.startsWith('/images/')) {
      status = 404;
      body = '';
    } else {
      body = {'ok': true};
    }
    req.response.statusCode = status;
    if (body is String) {
      req.response.write(body);
    } else if (body is List || body is Map) {
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(body));
    }
    await req.response.close();
  }

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Privacy.load();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(handle);
    MediaHubApi.baseUrl = 'http://127.0.0.1:${server.port}';
    MediaHubApi.extraHeaders = const {};
  });

  setUp(() {
    tasteItems = [];
    DetailPage.debugWarmHook = null;
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
    GlobalFeedPage.debugControllerFactory = null;
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    GlobalFeedPage.debugControllerFactory = (url, headers) => _fakeCtrl();
  });

  tearDown(() {
    GlobalFeedPage.debugControllerFactory = null;
    DetailPage.debugWarmHook = null;
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
  });

  tearDownAll(() async {
    await server.close(force: true);
  });

  Future<void> settle(WidgetTester tester, {int seconds = 20}) async {
    try {
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        Duration(seconds: seconds),
      );
    } catch (_) {
      // 列表页相邻分类预取时可能有一直转的 loading 指示，pumpAndSettle 等不到静止；
      // 这里退回固定时长 pump，足够 mock 响应渲染即可（冒烟断言仍照常执行）。
      await tester.pump(const Duration(seconds: 1));
    }
  }

  testWidgets('全局 5 Tab、聚合页、我的页和隐私按钮冒烟', (tester) async {
    await tester.pumpWidget(const MediaHubApp());
    await settle(tester);

    // 底部 5 个主 Tab
    expect(find.text('推荐'), findsOneWidget);
    expect(find.text('视频'), findsOneWidget);
    expect(find.text('图文'), findsOneWidget);
    expect(find.text('帖子'), findsOneWidget);
    expect(find.text('我的'), findsOneWidget);

    // 推荐流 mock 内容
    expect(find.text('Mock 推荐视频'), findsOneWidget);

    // 切到视频聚合
    await tester.tap(find.text('视频'));
    await settle(tester, seconds: 1);
    expect(find.text('全站视频'), findsOneWidget);
    expect(find.text('Mock 聚合-video'), findsOneWidget);

    // 切到我的
    await tester.tap(find.text('我的').last);
    await settle(tester, seconds: 1);
    expect(find.text('喜欢、追更、关注、下载都在这里'), findsOneWidget);

    // 右上角隐私蒙眼按钮：点一下开启、再点关闭
    final eye = find.byType(PrivacyEyeButton);
    expect(eye, findsWidgets);
    final before = Privacy.enabled.value;
    await tester.tap(eye.first);
    await tester.pump();
    expect(Privacy.enabled.value, !before);
    await tester.tap(eye.first);
    await tester.pump();
    expect(Privacy.enabled.value, before);
  });

  testWidgets('单源工作区：推荐流 / 底部推荐-列表切换 / 双列列表 / 切分类', (tester) async {
    // 源页推荐流会尝试真实解码，这里开启隐私蒙眼跳过控制器初始化，只验证进入/布局/切换。
    final prevPrivacy = Privacy.enabled.value;
    Privacy.enabled.value = true;
    addTearDown(() => Privacy.enabled.value = prevPrivacy);

    await tester.pumpWidget(const MediaHubApp());
    await settle(tester);

    // 从推荐页顶部「来源」进入来源切换 Sheet，选择糖心
    await tester.tap(find.text('来源'));
    await settle(tester);
    expect(find.text('切换来源'), findsOneWidget);
    final sheet = find.byType(BottomSheet);
    // 来源卡片同时有「糖」字头像与名称两处文本，取名称（最后一个）。
    await tester.tap(find.descendant(of: sheet, matching: find.text('糖心')).last);
    await settle(tester);
    expect(find.byType(SourceWorkspace), findsOneWidget, reason: '选择来源后进入单源工作区');
    expect(find.byType(FeedView), findsOneWidget, reason: '视频源推荐 tab 是复用全站的竖向推荐流');
    expect(find.text('Mock 源视频'), findsWidgets);

    // 底部 推荐 / 列表 切换
    expect(find.byKey(const ValueKey('source-bottom-tab-rec')), findsOneWidget);
    expect(find.byKey(const ValueKey('source-bottom-tab-list')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('source-bottom-tab-list')));
    await settle(tester);
    expect(find.byType(FeedView), findsNothing, reason: '列表模式不再渲染视频流');
    final gridFinder = find.descendant(of: find.byType(SourceWorkspace), matching: find.byType(GridView));
    expect(gridFinder, findsWidgets);
    final grid = tester.widget<GridView>(gridFinder.first);
    final delegate = grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
    expect(delegate.crossAxisCount, 2, reason: '源列表双列渲染');
    expect(find.byType(MediaCard), findsWidgets);
    expect(find.text('Mock 源视频'), findsOneWidget);

    // 切换顶部分类（标签）不报错、仍能出列表
    final tagTab = find.byKey(const ValueKey('source-top-tab-tag'));
    expect(tagTab, findsOneWidget);
    await tester.tap(tagTab);
    await settle(tester);
    expect(find.byType(SourceWorkspace), findsOneWidget);
    expect(find.text('Mock 源视频'), findsWidgets);
  });

  testWidgets('详情页：tx 无 eps 点播放进 PlayerPage；fetching/not_found 显示具体原因', (tester) async {
    DetailPage.debugWarmHook = (info) async {};
    PlayerPage.debugControllerFactory = (_, __, ___) => _fakeCtrl();
    PlayerPage.debugInitializeHook = (_) async {};
    final tx = sources.firstWhere((s) => s.key == 'tx');

    await tester.pumpWidget(MaterialApp(
      home: DetailPage(
        key: const ValueKey('e2e-detail-36560'),
        source: tx,
        item: const MediaItem(id: '36560', title: 'Mock 糖心无eps', cover: '', src: 'tx'),
      ),
    ));
    await settle(tester);
    expect(find.text('可播放'), findsOneWidget, reason: '无 eps 但 m3u8 可播');
    expect(find.text('立即播放'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('detail-play-overlay')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(PlayerPage), findsOneWidget);
    final player = tester.widget<PlayerPage>(find.byType(PlayerPage));
    expect(player.src, 'tx');
    expect(player.initialEp, 1);
    expect(player.episodes.length, 1, reason: '无 eps 的详情应构造默认第 1 集传给播放器');
    Navigator.of(tester.element(find.byType(PlayerPage))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // fetching：显示抓取中文案（页面销毁时自动重试定时器被取消）
    await tester.pumpWidget(MaterialApp(
      home: DetailPage(
        key: const ValueKey('e2e-detail-fetching'),
        source: tx,
        item: const MediaItem(id: 'fetching-1', title: '抓取中', cover: '', src: 'tx'),
      ),
    ));
    await settle(tester);
    expect(find.textContaining('正在从源站抓取'), findsWidgets, reason: 'fetching 显示具体原因');
    expect(find.textContaining('源站暂时无法访问'), findsNothing);

    // not_found：显示找不到文案，不显示重试
    await tester.pumpWidget(MaterialApp(
      home: DetailPage(
        key: const ValueKey('e2e-detail-notfound'),
        source: tx,
        item: const MediaItem(id: 'notfound-1', title: '已下架', cover: '', src: 'tx'),
      ),
    ));
    await settle(tester);
    expect(find.textContaining('找不到这条内容'), findsWidgets, reason: 'not_found 显示具体原因');
    expect(find.byKey(const ValueKey('detail-retry')), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('收藏页：98t 帖子进 Thread98Page，普通视频进 DetailPage', (tester) async {
    DetailPage.debugWarmHook = (info) async {};
    tasteItems = [
      {
        'src': '98t',
        'id': '4011041',
        'title': 'Mock 喜欢帖子',
        'kind': 'post',
        'cover': '',
        'url': '/t98/4011041',
      },
      {
        'src': 'yg',
        'id': '4826',
        'title': 'Mock 喜欢视频',
        'kind': 'video',
        'cover': '',
        'url': '',
      },
    ];

    await tester.pumpWidget(const MaterialApp(home: FavoritesPage()));
    await settle(tester);
    expect(find.text('Mock 喜欢帖子'), findsOneWidget);
    expect(find.text('Mock 喜欢视频'), findsOneWidget);

    await tester.tap(find.text('Mock 喜欢帖子'));
    await settle(tester);
    expect(find.byType(Thread98Page), findsOneWidget, reason: '98t 收藏帖进帖子页');
    expect(tester.widget<Thread98Page>(find.byType(Thread98Page)).tid, '4011041');
    expect(find.byType(DetailPage), findsNothing);
    Navigator.of(tester.element(find.byType(Thread98Page))).pop();
    await settle(tester);

    await tester.tap(find.text('Mock 喜欢视频'));
    await settle(tester);
    expect(find.byType(DetailPage), findsOneWidget, reason: '普通视频收藏进详情页');
    final detail = tester.widget<DetailPage>(find.byType(DetailPage));
    expect(detail.source.key, 'yg');
    expect(detail.item.id, '4826');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('搜索：t98 结果归一为 98t 并进帖子页', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: SearchPage()));
    await settle(tester);

    await tester.enterText(find.byType(TextField).first, '公公');
    await tester.tap(find.text('搜索'));
    await settle(tester);
    expect(find.text('Mock 98堂帖子'), findsOneWidget);

    await tester.tap(find.text('Mock 98堂帖子'));
    await settle(tester);
    expect(find.byType(Thread98Page), findsOneWidget, reason: 't98 搜索结果必须进帖子页');
    expect(find.byType(DetailPage), findsNothing);
    expect(tester.widget<Thread98Page>(find.byType(Thread98Page)).tid, '4026833');
  });
}
