import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/app_info.dart';
import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/screens/global_feed_page.dart';
import 'package:mediahub_app/screens/home_shell.dart';
import 'package:mediahub_app/screens/image_viewer_page.dart';
import 'package:mediahub_app/screens/profile_page.dart';
import 'package:mediahub_app/screens/source_workspace.dart';
import 'package:mediahub_app/services/cache_cleaner.dart';
import 'package:mediahub_app/services/disk_image_cache.dart';
import 'package:mediahub_app/services/source_cats.dart';
import 'package:mediahub_app/widgets/source_cat_bar.dart';

MhVideoController _fakeCtrl({double durSec = 600, double posSec = 60}) {
  final c = MhVideoController.networkUrl(Uri.parse('https://example.test/v.m3u8'));
  c.value.isInitialized = true;
  c.value.isPlaying = true;
  c.value.duration = Duration(milliseconds: (durSec * 1000).round());
  c.value.position = Duration(milliseconds: (posSec * 1000).round());
  c.value.size = const Size(1280, 720);
  return c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    DiskImageCache.resetForTest();
    CacheCleaner.tempDirOverride = null;
    CacheCleaner.appCacheDirOverride = null;
  });

  group('v4.3 设置页版本诊断（A）', () {
    test('AppInfo 版本/构建诊断文本包含版本号、构建号、后端与 Git', () {
      expect(AppInfo.versionLabel, '${AppInfo.version} (${AppInfo.buildNumber})');
      final text = AppInfo.diagnostics('http://192.168.5.10:8890/');
      expect(text, contains('MediaHub iOS ${AppInfo.version} (${AppInfo.buildNumber})'));
      expect(text, contains('后端：http://192.168.5.10:8890'));
      expect(text, contains('Git：${AppInfo.shortGit}'));
      expect(text, contains('构建：${AppInfo.buildTimeText}'));
    });

    testWidgets('设置页展示版本信息，长按复制诊断文本', (tester) async {
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') calls.add(call);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

      await tester.pumpWidget(const MaterialApp(home: ProfilePage()));
      await tester.pump();
      expect(find.text('关于与诊断（长按复制）'), findsOneWidget);
      expect(find.text('App 版本'), findsOneWidget);
      expect(find.text(AppInfo.versionLabel), findsOneWidget);
      expect(find.text('后端地址'), findsOneWidget);
      expect(find.text(MediaHubApi.baseUrl), findsWidgets);
      expect(find.text('Git / 构建'), findsOneWidget);

      await tester.longPress(find.text('App 版本'));
      await tester.pump();
      expect(calls, isNotEmpty);
      final text = '${(calls.last.arguments as Map)['text']}';
      expect(text, contains('MediaHub iOS ${AppInfo.version} (${AppInfo.buildNumber})'));
      expect(text, contains(MediaHubApi.baseUrl));
      await tester.pump(const Duration(seconds: 2));
    });
  });

  group('v4.3 图集缩放交互（B）', () {
    testWidgets('InteractiveViewer 放宽到 0.8x 且放大后可平移；双击 2.5x 以点击点为中心，再双击复位', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const MaterialApp(
        home: ImageViewerPage(images: ['/api/s/img?u=https%3A%2F%2Fcdn.test%2Fa.jpg'], initialIndex: 0),
      ));
      await tester.pump();
      final iv = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
      expect(iv.minScale, 0.8);
      expect(iv.maxScale, 4);
      expect(iv.panEnabled, isTrue);

      // 双击 (100, 300) → 放大 2.5x 且该点保持不动（以点击点为中心）
      await tester.tapAt(const Offset(100, 300));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(const Offset(100, 300));
      await tester.pump(const Duration(milliseconds: 50));
      final tc = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer)).transformationController!;
      expect(tc.value.getMaxScaleOnAxis(), closeTo(2.5, 0.001));
      final mapped = MatrixUtils.transformPoint(tc.value, const Offset(100, 300));
      expect(mapped.dx, closeTo(100, 0.5));
      expect(mapped.dy, closeTo(300, 0.5));

      // 双指捏到 0.8x 后松手 → 回弹到 1x
      tc.value = Matrix4.identity()..scale(0.8, 0.8);
      final iv2 = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
      iv2.onInteractionEnd!(ScaleEndDetails());
      await tester.pumpAndSettle();
      expect(tester.widget<InteractiveViewer>(find.byType(InteractiveViewer)).transformationController!.value.getMaxScaleOnAxis(),
          closeTo(1.0, 0.001));

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('放大状态下左右滑不会误切图；恢复 1x 后左右滑可切图', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const MaterialApp(
        home: ImageViewerPage(images: ['https://example.test/a.jpg', 'https://example.test/b.jpg'], initialIndex: 0),
      ));
      await tester.pump();
      expect(find.text('1 / 2'), findsOneWidget);

      // 双击放大
      await tester.tapAt(const Offset(180, 300));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(const Offset(180, 300));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('放大中'), findsOneWidget);

      // 放大时左滑不切图（明确不误触）
      await tester.flingFrom(const Offset(300, 300), const Offset(-200, 0), 900);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('1 / 2'), findsOneWidget);

      // 双击复位后左滑切到下一张
      await tester.tapAt(const Offset(180, 300));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(const Offset(180, 300));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.flingFrom(const Offset(300, 300), const Offset(-220, 0), 900);
      await tester.pumpAndSettle();
      expect(find.text('2 / 2'), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('v4.3 磁盘 LRU 图片缓存（C）', () {
    test('磁盘缓存 put/get/stats/clear 与按 src/url/w 分键', () async {
      final dir = await Directory.systemTemp.createTemp('mh_img_test_');
      DiskImageCache.dirOverride = dir.path;
      addTearDown(() {
        DiskImageCache.resetForTest();
        try { dir.deleteSync(recursive: true); } catch (_) {}
      });

      final png16 = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, ...List.filled(8, 7)]);
      expect(await DiskImageCache.get('tx', 'https://cdn.test/a.jpg', w: 400), isNull);
      await DiskImageCache.put('tx', 'https://cdn.test/a.jpg', png16, w: 400);
      final hit = await DiskImageCache.get('tx', 'https://cdn.test/a.jpg', w: 400);
      expect(hit, isNotNull);
      expect(hit!.length, 16);
      // 不同 w / src → 不同 key
      expect(await DiskImageCache.get('tx', 'https://cdn.test/a.jpg', w: 720), isNull);
      expect(await DiskImageCache.get('hg', 'https://cdn.test/a.jpg', w: 400), isNull);
      expect(DiskImageCache.keyOf('tx', 'https://cdn.test/a.jpg', 400), isNot(DiskImageCache.keyOf('tx', 'https://cdn.test/a.jpg', 720)));

      final st = await DiskImageCache.stats();
      expect(st.count, 1);
      expect(st.bytes, 16);

      final freed = await DiskImageCache.clear();
      expect(freed, 16);
      expect((await DiskImageCache.stats()).count, 0);
    });

    test('超过上限时按 LRU 淘汰最旧文件', () async {
      final dir = await Directory.systemTemp.createTemp('mh_img_lru_');
      DiskImageCache.dirOverride = dir.path;
      addTearDown(() {
        DiskImageCache.resetForTest();
        try { dir.deleteSync(recursive: true); } catch (_) {}
      });
      DiskImageCache.maxBytes = 1000;
      final bytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      await DiskImageCache.put('tx', 'u1', bytes, w: 100);
      await DiskImageCache.put('tx', 'u2', bytes, w: 100);
      await DiskImageCache.put('tx', 'u3', bytes, w: 100);
      // 人为拉开修改时间：u1 最旧，u3 最新
      final base = DateTime.now().subtract(const Duration(minutes: 10));
      for (final e in {'u1': 0, 'u2': 1, 'u3': 2}.entries) {
        final f = File('${dir.path}/${DiskImageCache.keyOf('tx', e.key, 100)}.img');
        await f.setLastModified(base.add(Duration(seconds: e.value)));
      }
      // 上限收到 16 字节 → 只能留最新 2 个（u2,u3）？每个 8 字节，16 恰好保留 2 个
      DiskImageCache.maxBytes = 16;
      await DiskImageCache.trim();
      final st = await DiskImageCache.stats();
      expect(st.count, 2);
      expect(await DiskImageCache.get('tx', 'u1', w: 100), isNull, reason: '最旧的 u1 应被淘汰');
      expect(await DiskImageCache.get('tx', 'u3', w: 100), isNotNull);
    });

    test('getOrFetch：miss 时下载并落盘，第二次直接命中磁盘不再请求网络', () async {
      final dir = await Directory.systemTemp.createTemp('mh_img_fetch_');
      DiskImageCache.dirOverride = dir.path;
      addTearDown(() {
        DiskImageCache.resetForTest();
        try { dir.deleteSync(recursive: true); } catch (_) {}
      });
      var hits = 0;
      final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      final client = MockClient((req) async {
        hits++;
        return http.Response.bytes(png, 200);
      });
      final a = await DiskImageCache.getOrFetch('tx', 'https://cdn.test/p.jpg', w: 240, client: client);
      expect(a, isNotNull);
      final b = await DiskImageCache.getOrFetch('tx', 'https://cdn.test/p.jpg', w: 240, client: client);
      expect(b, isNotNull);
      expect(hits, 1, reason: '第二次应命中磁盘缓存');
      // 失败响应不落盘
      final bad = MockClient((_) async => http.Response('no', 404));
      expect(await DiskImageCache.getOrFetch('tx', 'https://cdn.test/miss.jpg', w: 240, client: bad), isNull);
    });

    test('清除图片缓存会清掉 mh_img，清除视频缓存保留 HLS 分片统计并清 hls', () async {
      final cache = await Directory.systemTemp.createTemp('mh_cache_all_');
      final imgDir = Directory('${cache.path}/mh_img')..createSync(recursive: true);
      File('${imgDir.path}/a.img').writeAsBytesSync(List.filled(2048, 1));
      final hlsDir = Directory('${cache.path}/hls')..createSync(recursive: true);
      File('${hlsDir.path}/seg.ts').writeAsBytesSync(List.filled(4096, 2));
      CacheCleaner.appCacheDirOverride = cache.path;
      CacheCleaner.tempDirOverride = '${cache.path}/tmp_empty';
      addTearDown(() {
        CacheCleaner.appCacheDirOverride = null;
        CacheCleaner.tempDirOverride = null;
        try { cache.deleteSync(recursive: true); } catch (_) {}
      });
      final usage = await CacheCleaner.usage();
      expect(usage.imageBytes, 2048);
      expect(usage.videoBytes, 4096);
      final freed = await CacheCleaner.clearAll();
      expect(freed, 2048 + 4096);
      expect(await CacheCleaner.usage(), (imageBytes: 0, videoBytes: 0));
    });
  });

  group('v4.3 顶部一级分类 tab 横滑（D）', () {
    testWidgets('v4.9 底栏内容区横滑跟手切换底栏 tab，我的页不参与', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const MaterialApp(home: HomeShell()));
      await tester.pump(const Duration(milliseconds: 50));
      int idx() => tester.widget<BottomNavigationBar>(find.byType(BottomNavigationBar)).currentIndex;
      expect(idx(), 0);

      // v5.7: 推荐流（tab 0）横滑不切底栏 tab
      await tester.flingFrom(const Offset(300, 300), const Offset(-220, 0), 900);
      await tester.pump(const Duration(milliseconds: 250));
      expect(idx(), 0, reason: '推荐流不触发顶部分类切换');

      // 列表 tab（视频）保持左右滑切换
      await tester.tap(find.text('视频').last);
      await tester.pump(const Duration(milliseconds: 250));
      expect(idx(), 1);
      await tester.flingFrom(const Offset(300, 300), const Offset(-220, 0), 900);
      await tester.pump(const Duration(milliseconds: 250));
      expect(idx(), 2, reason: '列表 tab 左滑切换');

      await tester.tap(find.text('我的'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(idx(), 4);

      // 我的页不参与横滑
      await tester.flingFrom(const Offset(300, 300), const Offset(-220, 0), 900);
      await tester.pump(const Duration(milliseconds: 250));
      expect(idx(), 4);

      await tester.pump(const Duration(seconds: 1));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    test('列表页顶部一级 tab：左滑下一个、右滑上一个、端点不动、低速忽略', () {
      expect(sourceTabSwipeTarget(4, 0, -500), 1);
      expect(sourceTabSwipeTarget(4, 2, -500), 3);
      expect(sourceTabSwipeTarget(4, 2, 500), 1);
      expect(sourceTabSwipeTarget(4, 0, 500), -1);
      expect(sourceTabSwipeTarget(4, 3, -500), -1);
      expect(sourceTabSwipeTarget(4, 1, -100), -1);
      expect(sourceTabSwipeTarget(1, 0, -500), -1);
    });
  });

  group('v4.3 推荐流增强（E）', () {
    test('仅左滑进入详情，右滑不响应', () {
      expect(FeedGestures.isDetailSwipe(-400), isTrue);
      expect(FeedGestures.isDetailSwipe(400), isFalse);
      expect(FeedGestures.isDetailSwipe(100), isFalse);
      expect(FeedGestures.isDetailSwipe(0), isFalse);
    });

    test('预取窗为 3 条', () {
      expect(GlobalFeedPage.prefetchWindow, 3);
    });

    testWidgets('底部进度条：拖动时显示时间/百分比，松手跳转；展开后可拖 Slider 与全屏', (tester) async {
      final ctrl = _fakeCtrl(durSec: 600, posSec: 60);
      var fullscreen = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          backgroundColor: Colors.black,
          body: Align(
            alignment: Alignment.bottomCenter,
            child: FeedBottomControls(controller: ctrl, onFullscreen: () => fullscreen++),
          ),
        ),
      ));
      await tester.pump();
      // 收起态：横向拖动显示 HUD（时间 / 百分比）
      final g = await tester.startGesture(tester.getCenter(find.byType(LinearProgressIndicator)));
      await g.moveBy(const Offset(30, 0));
      await g.moveBy(const Offset(120, 0));
      await tester.pump();
      expect(find.byKey(const ValueKey('feed-drag-hud')), findsOneWidget);
      expect(find.textContaining('%'), findsOneWidget);
      await g.up();
      await tester.pump();
      expect(find.byKey(const ValueKey('feed-drag-hud')), findsNothing);

      // 点开 → 展开面板，有 Slider 与全屏按钮
      await tester.tap(find.byType(LinearProgressIndicator));
      await tester.pump();
      expect(find.byKey(const ValueKey('feed-seek-slider')), findsOneWidget);
      expect(find.text('全屏'), findsOneWidget);
      expect(find.textContaining('01:00 / 10:00'), findsOneWidget);

      // 拖动 Slider 时显示时间/百分比预览
      final sc = tester.getCenter(find.byKey(const ValueKey('feed-seek-slider')));
      final g2 = await tester.startGesture(sc);
      await g2.moveBy(const Offset(80, 0));
      await tester.pump();
      expect(find.textContaining('%'), findsOneWidget);
      await g2.up();
      await tester.pump();

      // 全屏按钮触发回调
      await tester.tap(find.text('全屏'));
      await tester.pump();
      expect(fullscreen, 1);
    });
  });

  group('v4.3 原图入口（F）', () {
    testWidgets('初始只请求缩略图，点击「原图」后才请求原图，失败可重试', (tester) async {
      final reqs = <String>[];
      ImageViewerPage.debugOnRequest = (kind, url) => reqs.add(kind);
      addTearDown(() => ImageViewerPage.debugOnRequest = null);

      await tester.pumpWidget(const MaterialApp(
        home: ImageViewerPage(images: ['/api/s/img?u=https%3A%2F%2Fcdn.test%2Fa.jpg'], initialIndex: 0),
      ));
      await tester.pump();
      expect(reqs, contains('thumb'));
      expect(reqs.contains('orig'), isFalse, reason: '初始只拉缩略图，不请求原图');
      final btn = find.byKey(const ValueKey('viewer-orig-btn'));
      expect(btn, findsOneWidget);
      expect(find.descendant(of: btn, matching: find.text('原图')), findsOneWidget, reason: '未加载保持原样文案');

      await tester.tap(btn);
      await tester.pump();
      expect(reqs.contains('orig'), isTrue, reason: '点击后才请求原图');
      await tester.pump(const Duration(milliseconds: 50));
      // 点击后进入加载态（测试环境网络不可用，最终会落到可重试态）
      expect(find.text('原图'), findsNothing);
      expect(find.textContaining('原图'), findsWidgets);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('v4.3 列表页二级分类（G）', () {
    test('nav cats 解析：按配置顺序并过滤 hidden', () {
      final cfg = {
        'cats': {
          'tx/tag': {
            'order': ['人妻', '熟女', '巨乳'],
            'hidden': ['巨乳'],
          }
        }
      };
      expect(SourceCats.parseNavCats(cfg, 'tx', 'tag'), ['人妻', '熟女']);
      expect(SourceCats.parseNavHidden(cfg, 'tx', 'tag'), {'巨乳'});
      expect(SourceCats.parseNavCats(cfg, 'tx', 'rec'), isEmpty);
    });

    test('二级分类随列表请求带上 id / cats 参数，默认不改变请求', () async {
      final queries = <Map<String, String>>[];
      final client = MockClient((req) async {
        queries.add(req.url.queryParameters);
        return http.Response.bytes(
          utf8.encode(jsonEncode({
            'items': [
              {'id': 'v1', 'title': '视频一', 'cover': '', 'src': 'tx'}
            ],
            'has_more': false,
          })),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      await http.runWithClient(() async {
        await MediaHubApi.instance.list('tx', 'tag', page: 1);
        expect(queries.last.containsKey('id'), isFalse, reason: '默认列表不带二级分类参数');
        expect(queries.last['kind'], 'tag');

        await MediaHubApi.instance.list('tx', 'tag', page: 1, extra: {'id': '人妻', 'cats': '人妻,熟女'});
        expect(queries.last['id'], '人妻');
        expect(queries.last['cats'], '人妻,熟女');
        expect(queries.last['kind'], 'tag');
      }, () => client);
    });

    testWidgets('二级分类条：可多选、顶部可见已选状态、支持清空与筛选面板', (tester) async {
      var selected = <String>{};
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (ctx, setState) => Column(
              children: [
                SourceCatBar(
                  cats: const [SourceCat('人妻', count: 12), SourceCat('熟女'), SourceCat('巨乳')],
                  selected: selected,
                  onChanged: (next) => setState(() => selected = next),
                ),
              ],
            ),
          ),
        ),
      ));
      await tester.pump();
      expect(find.text('二级分类'), findsNothing, reason: 'v5.1 去掉「二级分类」文字标签');
      expect(find.byKey(const ValueKey('cat-chip-人妻')), findsOneWidget);

      // 多选：点两个 chip
      await tester.tap(find.byKey(const ValueKey('cat-chip-人妻')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('cat-chip-熟女')));
      await tester.pump();
      expect(selected, {'人妻', '熟女'});
      expect(find.text('人妻 ✓'), findsNothing, reason: 'v5.1 选中只换配色不加 ✓');
      expect(find.byKey(const ValueKey('cat-filter-badge')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('cat-filter-badge')), matching: find.text('2')), findsOneWidget);
      expect(find.textContaining('已选 2'), findsNothing, reason: 'v5.1 筛选按钮不显示已选N文字');
      expect(find.text('筛选'), findsNothing, reason: 'v5.1 筛选按钮只保留 tune 图标');
      expect(find.byKey(const ValueKey('cat-clear')), findsOneWidget);

      // 清空
      await tester.tap(find.byKey(const ValueKey('cat-clear')));
      await tester.pump();
      expect(selected, isEmpty);
      expect(find.byKey(const ValueKey('cat-clear')), findsNothing);
      expect(find.byKey(const ValueKey('cat-filter-badge')), findsNothing);

      // 筛选面板：全量勾选后应用
      await tester.tap(find.byKey(const ValueKey('cat-filter-btn')));
      await tester.pumpAndSettle();
      expect(find.text('二级分类筛选'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('cat-option-巨乳')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('cat-filter-apply')));
      await tester.pumpAndSettle();
      expect(selected, {'巨乳'});
    });
  });
}
