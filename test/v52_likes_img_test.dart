import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/models/models.dart';
import 'package:mediahub_app/screens/board98_page.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/screens/favorites_page.dart';
import 'package:mediahub_app/screens/author_gallery_pages.dart';
import 'package:mediahub_app/services/disk_image_cache.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';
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
    DetailPage.debugWarmHook = null;
    UiLayout.resetForTest();
  });

  group('v5.2 详情 eps 兼容（tx 等只给 m3u8 的源）', () {
    test('tx 详情无 eps 但有 m3u8/local → 构造默认单集 ep=1；图集不构造', () {
      final tx = MediaDetail.fromJson({
        'id': '36560',
        'title': '糖心仙剑',
        'm3u8': 'https://cdn.test/index.m3u8',
        'local': true,
        'cover': '/api/tx/cover?id=36560&w=800',
      });
      expect(tx.playable, isTrue);
      expect(tx.eps.length, 1);
      expect(tx.eps.first.ep, 1);
      expect(tx.eps.first.title, '第 1 集');

      final gallery = MediaDetail.fromJson({
        'id': 'g1',
        'title': '图集',
        'playable': false,
        'imgs': ['https://cdn.test/a.jpg'],
        'm3u8': '',
      });
      expect(gallery.eps, isEmpty, reason: '图集/不可播内容不能凭空造集');

      final yg = MediaDetail.fromJson({
        'title': '有五个姐姐的我第三季',
        'eps': [
          {'ep': 1, 'id': 193924},
          {'ep': 2, 'id': 194538},
        ],
        'playable': true,
      });
      expect(yg.eps.length, 2, reason: '已有 eps 的源不追加默认集');
    });
  });

  group('v5.2 我的喜欢点开路由（对齐 Web Fav.vue）', () {
    final likes = [
      {
        'src': '98t', 'id': '3942933', 'title': '98堂帖子', 'kind': 'post',
        'cover': '/files/98t/1.jpg', 'url': '/t98/3942933',
      },
      {
        'src': 'yg', 'id': '4826', 'title': '有五个姐姐的我第三季', 'kind': 'video',
        'cover': '/api/plugins/media/yg/4826/0', 'url': '',
      },
      {
        'src': 'gal', 'id': '92', 'title': '图集92', 'kind': 'gal',
        'cover': '', 'url': '/gal/92',
      },
      {
        'src': '98t', 'id': '4000001', 'title': '无url帖子', 'kind': 'post',
        'cover': '', 'url': '',
      },
    ];

    testWidgets('url 优先：/t98 → Thread98Page、/gal → GalleryDetailPage；无 url 时 yg → DetailPage', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final detailHits = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/taste/list') return _json({'total': likes.length, 'items': likes});
        if (p == '/api/s/detail') {
          detailHits.add('${req.url.queryParameters['src']}/${req.url.queryParameters['id']}');
          return _json({
            'title': '有五个姐姐的我第三季',
            'desc': 'desc',
            'eps': [
              {'ep': 1, 'id': 1},
              {'ep': 2, 'id': 2},
              {'ep': 3, 'id': 3},
              {'ep': 4, 'id': 4},
            ],
            'playable': true,
          });
        }
        if (p == '/api/98t/thread') {
          return _json({'tid': req.url.queryParameters['tid'], 'title': '帖子', 'imgs': [], 'floors': []});
        }
        if (p == '/api/gal/list') {
          return _json([
            {'id': 92, 'name': '图集92', 'count': 5},
          ]);
        }
        if (p == '/api/gal/imgs') return _json([]);
        if (p == '/api/ui/layout') return _json({});
        if (p == '/api/sub/list' || p == '/api/follow/author/list') return _json([]);
        if (p == '/api/s/related') return _json([]);
        if (p == '/api/s/done_eps') return _json({'eps': []});
        if (p == '/api/net/route') return _json({'img': 'proxy', 'img_webview': false});
        return _json({});
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: FavoritesPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        expect(find.text('98堂帖子'), findsOneWidget);
        expect(find.text('有五个姐姐的我第三季'), findsOneWidget);

        // 1) 98t 帖子带 /t98 url → 必须进帖子页而不是 DetailPage
        await tester.tap(find.text('98堂帖子'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(Thread98Page), findsOneWidget, reason: '98t 帖子应进 Thread98Page');
        expect(find.byType(DetailPage), findsNothing);
        Navigator.of(tester.element(find.byType(FavoritesPage))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        // 2) yg 4826 无 url → DetailPage，且请求带正确 src/id，能显示 4 集详情
        await tester.tap(find.text('有五个姐姐的我第三季'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.byType(DetailPage), findsOneWidget);
        expect(detailHits.contains('yg/4826'), isTrue, reason: '详情请求应为 src=yg&id=4826, hits=$detailHits');
        expect(find.text('选集 / 剧集'), findsOneWidget, reason: 'yg 4826 详情正常展示 4 集');
        Navigator.of(tester.element(find.byType(FavoritesPage))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        // 3) 无 url 的 98t 帖子也按 src/kind 兜底进 Thread98Page
        await tester.tap(find.text('无url帖子'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(Thread98Page), findsOneWidget, reason: '无 url 的 98t 也要进帖子页');
        Navigator.of(tester.element(find.byType(FavoritesPage))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        // 4) gal → GalleryDetailPage
        await tester.tap(find.text('图集92'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.byType(GalleryDetailPage), findsOneWidget);
      }, () => client);
    });
  });

  group('v5.2 图片失败不缓存 + 重试 + 上报', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('mh_v52_img_');
      DiskImageCache.dirOverride = dir.path;
    });
    tearDown(() {
      DiskImageCache.resetForTest();
      try { dir.deleteSync(recursive: true); } catch (_) {}
    });

    test('HTTP 200 但是错误页/HTML 不落盘；失败请求不留缓存文件', () async {
      final client = MockClient((req) async => http.Response('<html>error</html>', 200));
      final bytes = await DiskImageCache.getOrFetch('tx', 'https://cdn.test/bad.jpg', w: 400, client: client);
      expect(bytes, isNull, reason: '非图片字节必须拒绝');
      final entries = dir.listSync();
      expect(entries, isEmpty, reason: '失败图片不得写入磁盘缓存');

      final c500 = MockClient((req) async => http.Response('err', 500));
      final b2 = await DiskImageCache.getOrFetch('tx', 'https://cdn.test/500.jpg', w: 400, client: c500);
      expect(b2, isNull);
      expect(dir.listSync(), isEmpty);
    });

    test('坏缓存（非图片字节）读出即删并触发重新下载真正图片', () async {
      const url = 'https://cdn.test/heal.jpg';
      final f = File('${dir.path}/${DiskImageCache.keyOf('tx', url, 400)}.img');
      f.writeAsBytesSync(Uint8List.fromList('BROKEN'.codeUnits));
      var hits = 0;
      final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3]);
      final client = MockClient((req) async {
        hits++;
        return http.Response.bytes(png, 200);
      });
      final bytes = await DiskImageCache.getOrFetch('tx', url, w: 400, client: client);
      expect(hits, 1, reason: '坏缓存当 miss 重新下载');
      expect(bytes, isNotNull);
      expect(DiskImageCache.isValidImageBytes(bytes!), isTrue);
      final healed = f.readAsBytesSync();
      expect(DiskImageCache.isValidImageBytes(healed), isTrue);
    });

    testWidgets('RouteImage 解码/下载失败：最终失败时上报一次 /api/img/err（无用户信息）', (tester) async {
      tester.view.physicalSize = const Size(300, 300);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var imgHits = 0;
      final errReports = <Map<String, dynamic>>[];
      final paths = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        paths.add(p);
        if (p == '/api/net/route') return _json({'img': 'proxy', 'img_webview': false});
        if (p == '/api/tx/cover') { imgHits++; return http.Response('boom', 500); }
        if (p == '/api/img/err') {
          errReports.add((jsonDecode(req.body) as Map).cast<String, dynamic>());
          return _json({'ok': true, 'recorded': true});
        }
        return _json({});
      });

      DiskImageCache.skipDisk = true;
      DiskImageCache.clientFactory = () => client;
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 100,
              height: 100,
              child: RouteImage(src: 'tx', url: MediaHubApi.coverUrl('tx', const {'id': '4826'}), cacheWidth: 100),
            ),
          ),
        ));
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }
      }, () => client);

      expect(imgHits, greaterThanOrEqualTo(2), reason: '失败后应绕过磁盘缓存重下一次 paths=$paths');
      expect(errReports.length, 1, reason: '最终失败只上报一次');
      final rep = errReports.first;
      expect(rep['src'], 'tx');
      expect(rep['kind'], 'ios');
      expect((rep['status'] as String).isNotEmpty, isTrue);
      expect(rep['url'], contains('/api/tx/cover'));
      // 严禁携带用户/设备身份字段
      for (final k in rep.keys) {
        expect(['src', 'route', 'status', 'kind', 'url'].contains(k), isTrue, reason: '上报字段只应有技术字段，发现 $k');
      }
    });
  });
}
