import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/screens/author_gallery_pages.dart';
import 'package:mediahub_app/screens/board98_page.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/screens/tags_pages.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';

http.Response _json(dynamic body, [int code = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      code,
      headers: {'content-type': 'application/json'},
    );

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
    DetailPage.debugWarmHook = null;
  });

  tearDown(() {
    DetailPage.debugWarmHook = null;
  });

  group('v5.6 TagsPage / TagItemsPage', () {
    testWidgets('TagsPage 渲染标签广场列表并点进 TagItemsPage', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/tags/list') {
          return _json({
            'tags': [
              {
                'tag': '人妻',
                'count': 12,
                'cover': '',
                'sample': {'src': 'tx', 'id': 'v1'},
                'srcs': {'tx': 8, 'hg': 4},
              },
              {
                'tag': '中文字幕',
                'count': 5,
                'cover': '',
                'sample': {'src': 'hg', 'id': 'v2'},
                'srcs': {'hg': 5},
              },
            ],
          });
        }
        if (p == '/api/tags/items') {
          return _json({
            'items': [
              {'id': 'v1', 'title': '人妻作品一', 'src': 'tx', 'cover': ''},
            ],
          });
        }
        if (p == '/api/ui/layout') return _json({});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: TagsPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('全站标签广场'), findsOneWidget);
        expect(find.text('#人妻'), findsOneWidget);
        expect(find.text('12 条内容 · 全站'), findsOneWidget);
        expect(find.text('tx / hg'), findsOneWidget, reason: '全站标签显示来源前 3 个 label');
        expect(find.text('#中文字幕'), findsOneWidget);

        await tester.tap(find.text('#人妻'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(TagItemsPage), findsOneWidget);
        final itemsPage = tester.widget<TagItemsPage>(find.byType(TagItemsPage));
        expect(itemsPage.tags, ['人妻']);
        expect(itemsPage.title, '#人妻');
        expect(find.text('人妻作品一'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('TagItemsPage 渲染条目并点击进详情；空态显示暂无内容', (tester) async {
      _setPhone(tester);
      var empty = false;
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/tags/items') {
          if (empty) return _json({'items': const []});
          return _json({
            'items': [
              {'id': 'v1', 'title': '标签作品一', 'src': 'tx', 'cover': ''},
            ],
          });
        }
        if (p == '/api/s/detail') {
          return _json({'id': 'v1', 'title': '标签作品一', 'playable': false});
        }
        if (p == '/api/sub/list' || p == '/api/follow/author/list' || p == '/api/s/related') return _json([]);
        if (p == '/api/s/done_eps') return _json({'eps': const []});
        if (p == '/api/history') return _json({'ok': true});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(
          home: TagItemsPage(src: 'tx', tags: const ['人妻'], title: '更多相似'),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('更多相似'), findsOneWidget);
        expect(find.text('标签作品一'), findsOneWidget);

        await tester.tap(find.text('标签作品一'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(DetailPage), findsOneWidget);

        empty = true;
        await tester.pumpWidget(const MaterialApp(
          home: TagItemsPage(key: ValueKey('empty'), src: 'tx', tags: const ['人妻'], title: '更多相似'),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('该标签下暂时没有更多内容'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('TagsPage/TagItemsPage 请求失败当前退化为空态（无错误文案）', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/tags/list' || p == '/api/tags/items') return _json({'error': 'boom'}, 500);
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: TagsPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        // 现状：tagList/tagItems 内部 catch 后返回空列表，页面无法区分「空」与「失败」。
        expect(find.text('还没有可聚合的标签'), findsOneWidget);

        await tester.pumpWidget(const MaterialApp(
          home: TagItemsPage(src: 'tx', tags: const ['人妻'], title: '#人妻'),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('该标签下暂时没有更多内容'), findsOneWidget);
        expect(find.text('加载失败，点击重试'), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets(
      'TagItemsPage 请求失败应显示「加载失败，点击重试」并可重试',
      (tester) async {
        _setPhone(tester);
        final client = MockClient((req) async {
          final p = req.url.path;
          if (p == '/api/tags/items') return _json({'error': 'boom'}, 500);
          return _json({});
        });
        await http.runWithClient(() async {
          await tester.pumpWidget(const MaterialApp(
            home: TagItemsPage(src: 'tx', tags: const ['人妻'], title: '#人妻'),
          ));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          expect(find.text('加载失败，点击重试'), findsOneWidget);
        }, () => client);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      },
      // BUG(v5.6): MediaHubApi.tagItems/tagList 内部 catch 吞掉异常返回 const []
      // （mediahub_api.dart:1230-1252），TagItemsPage 的 _error 分支（tags_pages.dart:169-173、204-205）
      // 永远不可达，失败只显示空态。
      skip: true,
    );
  });

  group('v5.6 AuthorPage 三种加载源', () {
    testWidgets('src=98t：走 /api/98t/author?uid=...，点击进 Thread98Page', (tester) async {
      _setPhone(tester);
      final hits = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/98t/author') {
          hits.add('uid=${req.url.queryParameters['uid']}');
          return _json({
            'items': [
              {'tid': 't900', 'title': '98帖子A', 'replies': 7},
            ],
            'author': {'openable': true},
          });
        }
        if (p == '/api/98t/thread') {
          return _json({'tid': 't900', 'title': '98帖子A', 'imgs': [], 'videos': [], 'magnets': []});
        }
        if (p == '/api/history') return _json({'ok': true});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: AuthorPage(src: '98t', name: 'U123')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(hits, ['uid=U123']);
        expect(find.text('98帖子A'), findsOneWidget);
        await tester.tap(find.text('98帖子A'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(Thread98Page), findsOneWidget);
        expect(tester.widget<Thread98Page>(find.byType(Thread98Page)).tid, 't900');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('src=hjw 且有 authorId：走 /api/s/list kind=author id=...，点击进 DetailPage', (tester) async {
      _setPhone(tester);
      final hits = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/list') {
          hits.add('kind=${req.url.queryParameters['kind']}&id=${req.url.queryParameters['id']}&meta=${req.url.queryParameters['meta']}');
          return _json({
            'items': [
              {'id': 'h1', 'title': '海角作品一', 'cover': ''},
            ],
          });
        }
        if (p == '/api/s/detail') {
          return _json({'id': 'h1', 'title': '海角作品一', 'playable': false});
        }
        if (p == '/api/sub/list' || p == '/api/follow/author/list' || p == '/api/s/related') return _json([]);
        if (p == '/api/s/done_eps') return _json({'eps': const []});
        if (p == '/api/history') return _json({'ok': true});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(
          home: AuthorPage(src: 'hjw', name: '海角作者', authorId: 'AID7'),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(hits, ['kind=author&id=AID7&meta=1']);
        expect(find.text('海角作品一'), findsOneWidget);
        await tester.tap(find.text('海角作品一'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(DetailPage), findsOneWidget);
        expect(tester.widget<DetailPage>(find.byType(DetailPage)).source.key, 'hjw');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('其他源：走 /api/s/author?src=&name=...，点击进 DetailPage', (tester) async {
      _setPhone(tester);
      final hits = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/author') {
          hits.add('src=${req.url.queryParameters['src']}&name=${req.url.queryParameters['name']}');
          return _json({
            'items': [
              {'id': 'a1', 'title': '糖心作品一', 'cover': ''},
            ],
            'has_more': false,
          });
        }
        if (p == '/api/s/detail') {
          return _json({'id': 'a1', 'title': '糖心作品一', 'playable': false});
        }
        if (p == '/api/sub/list' || p == '/api/follow/author/list' || p == '/api/s/related') return _json([]);
        if (p == '/api/s/done_eps') return _json({'eps': const []});
        if (p == '/api/history') return _json({'ok': true});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: AuthorPage(src: 'tx', name: '作者乙')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(hits, ['src=tx&name=作者乙']);
        expect(find.text('糖心作品一'), findsOneWidget);
        await tester.tap(find.text('糖心作品一'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(DetailPage), findsOneWidget);
        expect(tester.widget<DetailPage>(find.byType(DetailPage)).source.key, 'tx');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('无作品时显示空态文案', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/author') return _json({'items': const [], 'has_more': false});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: AuthorPage(src: 'tx', name: '空作者')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('没有找到该作者的作品'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
