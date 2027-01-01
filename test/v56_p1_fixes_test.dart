import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/screens/author_gallery_pages.dart';
import 'package:mediahub_app/screens/search_page.dart';
import 'package:mediahub_app/screens/source_workspace.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';
import 'package:mediahub_app/state/privacy.dart';
import 'package:mediahub_app/widgets/cat_bar.dart';
import 'package:mediahub_app/widgets/media_card.dart';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackSettings.resetForTest();
    RoutePrefs.clearMemoryCache();
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    UiLayout.resetForTest();
    Privacy.enabled.value = false;
    MediaHubApi.clearTasteBansCache();
  });

  group('v5.6 P1 localList 分页 total', () {
    testWidgets('返回 total 时末页不足 20 条仍按 total 判断 hasMore', (tester) async {
      final client = MockClient((req) async {
        if (req.url.path == '/api/ls/list') {
          final page = int.tryParse(req.url.queryParameters['page'] ?? '1') ?? 1;
          final n = page == 1 ? 5 : (page == 2 ? 20 : 0);
          return _json({
            'total': 25,
            'items': [for (var i = 0; i < n; i++) {'id': 'p${page}_$i', 'title': '本地 $page-$i'}],
          });
        }
        return _json({});
      });
      await http.runWithClient(() async {
        final r1 = await MediaHubApi.instance.localList(page: 1);
        expect(r1.items.length, 5);
        expect(r1.hasMore, isTrue, reason: '第 1 页 5 条但 total=25，仍有下一页');

        final r2 = await MediaHubApi.instance.localList(page: 2);
        expect(r2.items.length, 20);
        expect(r2.hasMore, isFalse, reason: 'page2 后 40 >= total 25，已到底');
      }, () => client);
      await tester.pump(const Duration(milliseconds: 60));
    });

    testWidgets('无 total 时保持原 items.length>=20 语义', (tester) async {
      final client = MockClient((req) async {
        if (req.url.path == '/api/ls/list') {
          return _json({'items': [for (var i = 0; i < 5; i++) {'id': '$i', 'title': '本地 $i'}]});
        }
        return _json({});
      });
      await http.runWithClient(() async {
        final r = await MediaHubApi.instance.localList(page: 1);
        expect(r.hasMore, isFalse);
      }, () => client);
      await tester.pump(const Duration(milliseconds: 60));
    });
  });

  group('v5.6 P1 /api/taste/bans 过滤', () {
    testWidgets('SourceWorkspace 列表过滤被 ban 条目', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/list') {
          return _json({
            'items': [
              {'id': 'keep1', 'title': '保留条目', 'cover': ''},
              {'id': 'ban1', 'title': '被屏蔽条目', 'cover': ''},
            ],
            'has_more': false,
          });
        }
        if (p == '/api/taste/bans') {
          return _json({
            'items': [
              {'src': 'tx', 'vid': 'ban1'},
            ],
          });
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
        await tester.pump(const Duration(milliseconds: 140));
        final titles = tester.widgetList<MediaCard>(find.byType(MediaCard)).map((c) => c.item.id).toList();
        expect(titles, contains('keep1'));
        expect(titles, isNot(contains('ban1')), reason: '被 /api/taste/bans 屏蔽的条目不得展示');
        expect(find.text('被屏蔽条目'), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('SearchPage 搜索结果过滤被 ban 条目', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/ui') {
          return _json({
            'sources': [
              {'key': 'tx', 'name': '糖心', 'group': '视频类', 'ratio': 'video', 'tabs': [{'key': 'rec', 'label': '推荐'}]},
            ],
          });
        }
        if (p == '/api/nav/config') return _json({});
        if (p == '/api/s/search') {
          return _json([
            {'id': 'ok1', 'title': '正常结果', 'cover': '', 'src': 'tx'},
            {'id': 'bad1', 'title': '屏蔽结果', 'cover': '', 'src': 'tx'},
          ]);
        }
        if (p == '/api/taste/bans') {
          return _json({
            'items': [
              {'src': 'tx', 'vid': 'bad1'},
            ],
          });
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: SearchPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.enterText(find.byType(TextField).first, '测试');
        await tester.tap(find.text('搜索'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 160));
        expect(find.text('正常结果'), findsOneWidget);
        expect(find.text('屏蔽结果'), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.6 P1 搜索源清单 & tx 二级分类多选（v5.7 恢复并集）', () {
    testWidgets('SearchPage 取 /api/s/ui 启用源与 /api/search/sources 搜索能力的交集（t98 归一为 98t）', (tester) async {
      _setPhone(tester);
      var searchSourcesHits = 0;
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/ui') {
          return _json({
            'sources': [
              {'key': 'tx', 'name': '糖心', 'group': '视频类', 'ratio': 'video', 'tabs': [{'key': 'rec', 'label': '推荐'}]},
              {'key': 'hg', 'name': '黄果', 'group': '短剧类', 'ratio': 'video', 'tabs': [{'key': 'rec', 'label': '推荐'}]},
              {'key': 'cos', 'name': 'Cosplay', 'group': '图集类', 'ratio': 'image', 'tabs': [{'key': 'rec', 'label': '推荐'}]},
            ],
          });
        }
        if (p == '/api/nav/config') return _json({});
        if (p == '/api/search/sources') {
          searchSourcesHits++;
          return _json({
            'sources': [
              {'key': 'tx', 'name': '糖心'},
              {'key': 'hg', 'name': '黄果'},
              {'key': 't98', 'name': '98堂'},
              {'key': 'av321', 'name': '321AV', 'enabled': false},
            ],
          });
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: SearchPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(searchSourcesHits, 1, reason: '必须结合 /api/search/sources 判断搜索能力');
        expect(find.text('糖心'), findsWidgets);
        expect(find.text('黄果'), findsWidgets);
        expect(find.text('Cosplay'), findsNothing, reason: '不可搜索的图集源不得出现在搜索源清单');
        expect(find.text('321AV'), findsNothing, reason: '未启用/不在 ui 清单的源不得出现在搜索清单');
        expect(find.text('98堂'), findsNothing, reason: 'ui 未启用的 t98 不应只凭搜索清单出现');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('SearchPage t98 → 98t 归一后可选中并搜索', (tester) async {
      _setPhone(tester);
      final srcs = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/ui') {
          return _json({
            'sources': [
              {'key': 't98', 'name': '98堂', 'group': '帖子类', 'ratio': 'thread', 'tabs': [{'key': 'posts', 'label': '帖子'}]},
            ],
          });
        }
        if (p == '/api/search/sources') {
          return _json({
            'sources': [
              {'key': 't98', 'name': '98堂'},
            ],
          });
        }
        if (p == '/api/s/search') {
          srcs.add(req.url.queryParameters['src'] ?? '');
          return _json([
            {'id': '4026833', 'title': '98堂结果', 'cover': '', 'src': 't98'},
          ]);
        }
        if (p == '/api/taste/bans') return _json({'items': const []});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: SearchPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('98堂'), findsWidgets);
        await tester.enterText(find.byType(TextField).first, '关键词');
        await tester.tap(find.text('搜索'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 160));
        expect(srcs, contains('98t'), reason: '98堂搜索请求统一用 98t（t98 兼容别名结果少且无封面）');
        expect(srcs, isNot(contains('t98')));
        expect(find.text('98堂结果'), findsOneWidget);
        final card = tester.widget<MediaCard>(find.byType(MediaCard));
        expect(card.item.src, '98t', reason: '结果显示/跳转 key 归一为 98t');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('SearchPage /api/s/ui 失败时回退 searchSources 过滤 enabled', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/ui') return _json({'error': 'boom'}, 500);
        if (p == '/api/search/sources') {
          return _json({
            'sources': [
              {'key': 'tx', 'name': '糖心'},
              {'key': 't98', 'name': '98堂'},
              {'key': 'av321', 'name': '321AV', 'enabled': false},
            ],
          });
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: SearchPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('糖心'), findsWidgets);
        expect(find.text('98堂'), findsWidgets);
        expect(find.text('321AV'), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('tx 二级分类多选并集：cats 带全部选中项，id 取第一个', (tester) async {
      _setPhone(tester);
      final ids = <String>[];
      final catsQs = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/list') {
          final id = req.url.queryParameters['id'];
          if (id != null) ids.add(id);
          final cats = req.url.queryParameters['cats'];
          if (cats != null) catsQs.add(cats);
          return _json({'items': [{'id': 'v1', 'title': '糖心视频', 'cover': ''}], 'has_more': false});
        }
        if (p == '/api/tx/tags') {
          return _json({
            'tags': [
              {'name': '御姐'},
              {'name': '萝莉'},
            ],
          });
        }
        return _json({});
      });
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        // 切到「标签」tab（该 tab 才会拉 /api/tx/tags 二级分类）
        await tester.tap(find.text('标签'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('御姐'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.text('萝莉'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(catsQs.last, '御姐,萝莉', reason: '多选并集全部进 cats，不再截断为最后一个');
        expect(ids.last, '御姐', reason: 'id 保持第一个分类以兼容旧后端');
        expect(find.byKey(const ValueKey('cat-filter-badge')), findsOneWidget);
        expect(find.descendant(of: find.byKey(const ValueKey('cat-filter-badge')), matching: find.text('2')), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.6 P1 分类胶囊超长 & 作者页', () {
    testWidgets('CatBar 超长胶囊截断 ellipsis 不溢出', (tester) async {
      _setPhone(tester, 320);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: CatBar(
            items: const [CatBarItem('k', '这是一个非常非常非常非常非常非常非常非常非常非常长的分类名称', selected: true)],
            onSelect: (_) {},
          ),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
      final text = tester.widget<Text>(find.textContaining('这是一个非常'));
      expect(text.overflow, TextOverflow.ellipsis);
      expect(text.maxLines, 1);
    });

    testWidgets('AuthorPage 初始化关注状态、caoliu 隐藏抓取且隐藏不支持的假筛选', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/follow/author/list') {
          return _json([
            {'src': 'caoliu', 'aid': '作者A', 'name': '作者A'},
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
        expect(find.text('已关注'), findsOneWidget, reason: 'followList 命中时应初始化关注状态');
        expect(find.text('抓取新帖'), findsNothing, reason: 'caoliu 不支持抓取，应隐藏按钮');
        expect(find.text('热门'), findsNothing, reason: '不支持的假筛选 tab 必须隐藏');
        expect(find.text('图集'), findsNothing, reason: 'caoliu 不支持图集筛选');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('hjw 作者页支持图集筛选时展示「图集」并保留抓取按钮', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/follow/author/list') return _json([]);
        if (p == '/api/s/list') {
          return _json({
            'items': [
              {'id': 'p1', 'title': '作品1', 'cover': ''},
              {'id': 'i1', 'title': '图文1', 'cover': '', 'type': 'image'},
            ],
            'has_more': false,
          });
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: AuthorPage(src: 'hjw', name: '作者B', authorId: 'aid1')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 140));
        expect(find.text('图集'), findsOneWidget, reason: '列表含图文项时才展示图集 tab');
        expect(find.text('热门'), findsNothing);
        expect(find.text('抓取新帖'), findsOneWidget);
        expect(find.text('＋ 关注'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.6 P1 CI 工作流', () {
    test('ios-build.yml 保留 push main 并新增 pull_request 触发，产物命名不变', () {
      final s = File('.github/workflows/ios-build.yml').readAsStringSync();
      expect(s, contains('pull_request:'));
      expect(s, contains('branches: [main]'));
      expect(s, contains('MediaHub-iOS-unsigned.ipa'));
      expect(s, contains('name: MediaHub-iOS-unsigned'));
    });
  });
}
