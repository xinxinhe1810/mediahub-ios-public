import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/screens/author_gallery_pages.dart';
import 'package:mediahub_app/screens/board98_page.dart';
import 'package:mediahub_app/screens/image_viewer_page.dart';
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';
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
  c.value.position = const Duration(seconds: 5);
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
    UiLayout.resetForTest();
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
  });

  tearDown(() {
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
  });

  group('v5.6 98 堂帖子 Thread98Page', () {
    testWidgets('imgs 网格点击进 ImageViewerPage（带全部图片与初始下标）', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/98t/thread') {
          return _json({
            'tid': '4011041',
            'title': '帖子真标题',
            'imgs': ['https://cdn.test/a.jpg', 'https://cdn.test/b.jpg'],
            'videos': [],
            'magnets': [],
          });
        }
        if (p == '/api/history') return _json({'ok': true});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: Thread98Page(tid: '4011041', title: '列表标题')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(ImageViewerPage), findsNothing);
        // 两张图都渲染成网格图片
        expect(find.byType(RouteImage), findsNWidgets(2));
        await tester.tap(find.byType(RouteImage).first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(ImageViewerPage), findsOneWidget);
        final viewer = tester.widget<ImageViewerPage>(find.byType(ImageViewerPage));
        expect(viewer.images.length, 2);
        expect(viewer.initialIndex, 0);
        expect(viewer.title, '帖子真标题');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('videos 项点击进 PlayerPage，url 走 /api/98t/video?url=...', (tester) async {
      _setPhone(tester);
      PlayerPage.debugControllerFactory = (_, __, ___) => _fakeCtrl();
      PlayerPage.debugInitializeHook = (_) async {};
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/98t/thread') {
          return _json({
            'tid': '4011042',
            'title': '带视频帖子',
            'uid': '',
            'author': '',
            'imgs': [],
            'videos': [
              {'name': '视频A', 'url': 'https://cdn.test/a.mp4?x=1'},
            ],
            'magnets': [],
          });
        }
        if (p == '/api/history') return _json({'ok': true});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: Thread98Page(tid: '4011042', title: '带视频帖子')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('视频A'), findsOneWidget);
        await tester.tap(find.text('视频A'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byType(PlayerPage), findsOneWidget);
        final page = tester.widget<PlayerPage>(find.byType(PlayerPage));
        expect(page.url, contains('/api/98t/video?url='));
        expect(page.url, contains(Uri.encodeQueryComponent('https://cdn.test/a.mp4?x=1')));
        expect(page.sourceName, '98堂');
        expect(page.route, 'proxy');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('uid 作者行点击进 AuthorPage(src=98t, name=uid)', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/98t/thread') {
          return _json({
            'tid': '4011043',
            'title': '有作者帖子',
            'uid': 'U9001',
            'author': '作者甲',
            'imgs': [],
            'videos': [],
            'magnets': [],
          });
        }
        if (p == '/api/98t/author') {
          return _json({'items': const [], 'author': {'openable': true}});
        }
        if (p == '/api/history') return _json({'ok': true});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: Thread98Page(tid: '4011043', title: '有作者帖子')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('作者甲'), findsOneWidget);
        await tester.tap(find.text('作者甲'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(AuthorPage), findsOneWidget);
        final page = tester.widget<AuthorPage>(find.byType(AuthorPage));
        expect(page.src, '98t');
        expect(page.name, 'U9001', reason: '98t 作者页按 uid 拉列表');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('请求失败显示失败文案；权限不足显示服务端 notice', (tester) async {
      _setPhone(tester);
      var permBlocked = false;
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/98t/thread') {
          if (!permBlocked) return _json({'error': 'boom'}, 500);
          return _json({'perm_blocked': true, 'notice': '帖子需登录后查看'});
        }
        if (p == '/api/history') return _json({'ok': true});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: Thread98Page(tid: 'bad1', title: '失败帖')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('帖子加载失败或权限不足'), findsOneWidget);

        permBlocked = true;
        await tester.pumpWidget(const MaterialApp(home: Thread98Page(key: ValueKey('perm'), tid: 'bad2', title: '权限帖')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('帖子需登录后查看'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.6 Board98Page 板块', () {
    testWidgets('正常渲染板块 chips 与帖子卡片', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/98t/boards') {
          return _json([
            {'fid': 155, 'name': '国产原创'},
            {'fid': 2, 'name': '亚洲无码'},
          ]);
        }
        if (p == '/api/98t/board') {
          return _json({
            'items': [
              {'tid': 'p1', 'title': '帖子一', 'nimg': 3, 'author': '作者'},
            ],
            'has_more': false,
          });
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: Board98Page()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('国产原创'), findsOneWidget);
        expect(find.text('亚洲无码'), findsOneWidget);
        expect(find.text('帖子一'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('板块加载失败当前显示「这个板块暂时没有内容」（无错误态/重试）', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/98t/boards') return _json([]);
        if (p == '/api/98t/board') return _json({'error': 'upstream'}, 500);
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: Board98Page()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        // 当前实现：catch 后只把 loading 置 false，空列表落到空态文案，没有重试入口。
        expect(find.text('这个板块暂时没有内容'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets(
      '板块加载失败应显示重试而不是空态文案',
      (tester) async {
        _setPhone(tester);
        final client = MockClient((req) async {
          final p = req.url.path;
          if (p == '/api/98t/boards') return _json([]);
          if (p == '/api/98t/board') return _json({'error': 'upstream'}, 500);
          return _json({});
        });
        await http.runWithClient(() async {
          await tester.pumpWidget(const MaterialApp(home: Board98Page()));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          expect(find.text('这个板块暂时没有内容'), findsNothing);
          expect(find.text('重试'), findsOneWidget);
        }, () => client);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      },
      // BUG(v5.6): Board98Page._load catch 未记录失败态，board98_page.dart:92-98 失败后直接落空态，
      // board98_page.dart:170-171 只显示「这个板块暂时没有内容」，没有重试按钮。
      skip: true,
    );
  });

  group('v5.6 GalleryPage / GalleryDetailPage', () {
    testWidgets('GalleryPage 渲染图集列表（名称与张数）并点进详情', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/gal/list') {
          return _json([
            {'id': '4937', 'name': '图集A', 'count': 3},
            {'id': '4938', 'name': '图集B', 'count': 5},
          ]);
        }
        if (p == '/api/gal/videos') return _json([]);
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: GalleryPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('图集'), findsOneWidget);
        expect(find.text('图集A'), findsOneWidget);
        expect(find.text('3 图'), findsOneWidget);
        expect(find.text('图集B'), findsOneWidget);
        expect(find.text('5 图'), findsOneWidget);

        await tester.tap(find.text('图集A'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(GalleryDetailPage), findsOneWidget);
        final detail = tester.widget<GalleryDetailPage>(find.byType(GalleryDetailPage));
        expect(detail.gid, 4937);
        expect(detail.name, '图集A');
        expect(detail.count, 3);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('GalleryDetailPage 显示张数与视频条数，count 决定网格图片数', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        if (req.url.path == '/api/gal/videos') {
          return _json([
            {'i': 0, 'name': '花絮一'},
          ]);
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(
          home: GalleryDetailPage(gid: 4937, name: '图集A', count: 3),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('3 张图 · 1 个视频'), findsOneWidget);
        expect(find.text('花絮一'), findsOneWidget);
        // 3 张网格图 + 1 张视频缩略图
        expect(find.byType(Image), findsNWidgets(4));
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('GalleryDetailPage count=0 当前显示 0 张图空白（未回查 galList / galVideos）', (tester) async {
      _setPhone(tester);
      final galListHits = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        galListHits.add(p);
        if (p == '/api/gal/list') {
          return _json([
            {'id': '88', 'name': '无计数图集', 'count': 5},
          ]);
        }
        if (p == '/api/gal/videos') return _json([]);
        return _json({});
      });
      await http.runWithClient(() async {
        // 现状：GalleryPage 把列表里缺失的 count 当 0 传下来，GalleryDetailPage 也不查 galList，
        // 于是显示「0 张图」且网格为空。预期：应像 MePage 一样回退查 galList（或 galVideos）拿到张数。
        await tester.pumpWidget(const MaterialApp(
          home: GalleryDetailPage(gid: 88, name: '无计数图集', count: 0),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('0 张图'), findsOneWidget);
        expect(find.byType(Image), findsNothing);
        expect(galListHits.contains('/api/gal/list'), isFalse,
            reason: '当前实现不从 galList 回退拿 count');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets(
      'GalleryDetailPage count=0 时应回退 galList 拿到正确张数',
      (tester) async {
        _setPhone(tester);
        final client = MockClient((req) async {
          final p = req.url.path;
          if (p == '/api/gal/list') {
            return _json([
              {'id': '88', 'name': '无计数图集', 'count': 5},
            ]);
          }
          if (p == '/api/gal/videos') return _json([]);
          return _json({});
        });
        await http.runWithClient(() async {
          await tester.pumpWidget(const MaterialApp(
            home: GalleryDetailPage(gid: 88, name: '无计数图集', count: 0),
          ));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 150));
          expect(find.text('5 张图'), findsOneWidget);
        }, () => client);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      },
      // BUG(v5.6): GalleryDetailPage 只使用构造传入的 count，count<=0 时不会查 galList/
      // galVideos 回退，author_gallery_pages.dart:370、416-458、552 渲染成 0 张图空白（MePage 有回退，GalleryPage 没有）。
      skip: true,
    );

    testWidgets('GalleryPage 列表缺 count 时当前展示 0 图并透传 count=0（记录现状）', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/gal/list') {
          return _json([
            {'id': '99', 'name': '缺字段图集'},
          ]);
        }
        if (p == '/api/gal/videos') return _json([]);
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: GalleryPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('缺字段图集'), findsOneWidget);
        expect(find.text('0 图'), findsOneWidget, reason: '现状：列表缺少 count 字段时按 0 展示');
        await tester.tap(find.text('缺字段图集'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.widget<GalleryDetailPage>(find.byType(GalleryDetailPage)).count, 0);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
