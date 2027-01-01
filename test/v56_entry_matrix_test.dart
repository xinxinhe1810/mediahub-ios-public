import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/screens/agg_search_page.dart';
import 'package:mediahub_app/screens/author_gallery_pages.dart';
import 'package:mediahub_app/screens/board98_page.dart';
import 'package:mediahub_app/screens/favorites_page.dart';
import 'package:mediahub_app/screens/history_page.dart';
import 'package:mediahub_app/screens/home_shell.dart';
import 'package:mediahub_app/screens/me_page.dart';
import 'package:mediahub_app/screens/more_pages.dart';
import 'package:mediahub_app/screens/profile_page.dart';
import 'package:mediahub_app/screens/source_workspace.dart';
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

void _setTall(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 3200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

MockClient _profileClient() => MockClient((req) async {
      final p = req.url.path;
      if (p == '/api/src/all') return _json({'groups': const []});
      if (p == '/api/plugins/list') return _json({'plugins': const []});
      if (p == '/api/jobs') return _json(const []);
      if (p == '/api/sub/list') return _json(const []);
      if (p == '/api/av/washlist') return _json({'items': const []});
      if (p == '/api/gal/list') return _json(const []);
      if (p == '/api/bridge/sources') return _json({'plugins': const [], 'native': const []});
      if (p == '/api/tags/list') return _json({'tags': const []});
      if (p == '/api/filters/list') return _json({'rules': const []});
      if (p == '/api/history') return _json({'items': const [], 'total': 0});
      if (p == '/api/taste/list') return _json({'items': const [], 'total': 0});
      if (p == '/api/ui/layout') return _json({});
      return _json({});
    });

/// HomeShell 底层 mock：推荐流/聚合页/我的页都返回空，来源目录由测试场景决定。
MockClient _homeClient({
  bool uiFails = false,
  List<Map<String, dynamic>>? uiSources,
  bool srcAllFails = true,
  List<String>? srcAllEnabled,
}) =>
    MockClient((req) async {
      final p = req.url.path;
      if (p == '/api/s/ui') {
        if (uiFails) return _json({'error': 'boom'}, 500);
        return _json({'sources': uiSources ?? const []});
      }
      if (p == '/api/src/all') {
        if (srcAllFails) return _json({'error': 'boom'}, 500);
        return _json({
          'groups': [
            {
              'title': '全部',
              'items': [
                for (final k in (srcAllEnabled ?? const <String>[])) {'key': k, 'enabled': true},
              ],
            },
          ],
        });
      }
      if (p == '/api/rec/feed') return _json({'items': const []});
      if (p == '/api/agg/filters') return _json(const []);
      if (p == '/api/agg/list') return _json({'items': const [], 'has_more': false});
      if (p == '/api/taste/list') return _json({'items': const [], 'total': 0});
      if (p == '/api/sub/list' || p == '/api/follow/author/list') return _json(const []);
      if (p == '/api/jobs') return _json(const []);
      if (p == '/api/98t/boards') return _json(const []);
      if (p == '/api/98t/board') return _json({'items': const [], 'has_more': false});
      if (p == '/api/ls/dirs') return _json(const []);
      if (p == '/api/ls/list') return _json({'items': const [], 'has_more': false});
      if (p == '/api/gal/list') return _json(const []);
      if (p == '/api/ui/layout') return _json({});
      return _json({});
    });

Future<void> _pumpHome(WidgetTester tester, MockClient client) async {
  await http.runWithClient(() async {
    await tester.pumpWidget(const MaterialApp(home: HomeShell()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 120));
  }, () => client);
}

Future<void> _openSwitcher(WidgetTester tester) async {
  await tester.tap(find.text('来源'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  expect(find.text('切换来源'), findsOneWidget);
}

Future<void> _filterSwitcher(WidgetTester tester, String keyword) async {
  await tester.enterText(find.byType(CupertinoSearchTextField), keyword);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 80));
}

Finder _tile(String label) =>
    find.descendant(of: find.byType(GridView), matching: find.text(label));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackSettings.resetForTest();
    RoutePrefs.clearMemoryCache();
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    UiLayout.resetForTest();
  });

  group('v5.6 入口矩阵：ProfilePage', () {
    final entries = <String, Type>{
      'MediaHub API': ServerSettingsPage,
      '源站开关': SourcesPage,
      '插件与过滤': PluginsPage,
      '下载记录': JobsPage,
      '订阅追更': SubsPage,
      '洗版记录': WashPage,
      '图集': GalleryPage,
      '聚合搜索': AggSearchPage,
      '标签广场': TagsPage,
      '过滤词管理': FiltersPage,
      '观看记录': HistoryPage,
      '喜欢 / 不喜欢': FavoritesPage,
    };

    testWidgets('各入口点击跳到对应页面（表驱动）', (tester) async {
      _setTall(tester);
      final client = _profileClient();
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: ProfilePage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        for (final e in entries.entries) {
          final finder = find.text(e.key);
          expect(finder, findsWidgets, reason: '缺少入口：${e.key}');
          await tester.ensureVisible(finder.first);
          await tester.pump();
          await tester.tap(finder.first);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.byType(e.value), findsOneWidget, reason: '${e.key} 应跳到 ${e.value}');
          Navigator.of(tester.element(find.byType(e.value))).pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.byType(ProfilePage), findsOneWidget);
        }
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.6 入口矩阵：MePage 4 个 tab', () {
    testWidgets('喜欢/追更/关注/下载 各 tab 渲染对应数据', (tester) async {
      _setTall(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/taste/list') {
          return _json({
            'total': 1,
            'items': [
              {'src': 'tx', 'id': 'v1', 'title': '喜欢的视频', 'cover': ''},
            ],
          });
        }
        if (p == '/api/sub/list') {
          return _json([
            {
              'src': 'tx', 'vid': 'v2', 'title': '追更短剧',
              'total_eps': 10, 'local_eps': 2, 'pending_eps': 8,
            },
          ]);
        }
        if (p == '/api/follow/author/list') {
          return _json([
            {'src': 'hjw', 'aid': 'A1', 'name': '海角作者', 'enabled': 1},
          ]);
        }
        if (p == '/api/jobs') {
          return _json([
            {'src': 'tx', 'vid': 'v3', 'title': '下载影片', 'done': 2, 'total': 5, 'failed': 0, 'eps': const []},
          ]);
        }
        if (p == '/api/ui/layout') return _json({});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: MePage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.text('喜欢的视频'), findsOneWidget);

        await tester.tap(find.text('追更'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.text('追更短剧 ›'), findsOneWidget);
        expect(find.text('糖心 · 10 集 · 本地 2 · 待下 8'), findsOneWidget);

        await tester.tap(find.text('关注'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.text('海角作者 ›'), findsOneWidget);
        expect(find.text('海角作者 · 每天抓最新帖'), findsOneWidget);

        await tester.tap(find.text('下载'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.text('下载影片'), findsOneWidget);
        expect(find.text('糖心 · 完成 2/5 集'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('4 个 tab 空态文案', (tester) async {
      _setTall(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/taste/list') return _json({'total': 0, 'items': const []});
        if (p == '/api/sub/list' || p == '/api/follow/author/list' || p == '/api/jobs') return _json(const []);
        if (p == '/api/ui/layout') return _json({});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: MePage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.text('还没有喜欢的内容'), findsOneWidget);

        await tester.tap(find.text('追更'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.text('还没有追更的剧'), findsOneWidget);

        await tester.tap(find.text('关注'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.text('还没有关注的作者'), findsOneWidget);

        await tester.tap(find.text('下载'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.text('还没有下载任务'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.6 入口矩阵：HomeShell 来源切换与目录降级', () {
    testWidgets('来源切换 gal → GalleryPage', (tester) async {
      _setPhone(tester);
      await _pumpHome(tester, _homeClient());
      await _openSwitcher(tester);
      await _filterSwitcher(tester, '图集');
      expect(_tile('图集'), findsWidgets);
      await tester.tap(_tile('图集').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(GalleryPage), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('来源切换 98t → Board98Page', (tester) async {
      _setPhone(tester);
      await _pumpHome(tester, _homeClient());
      await _openSwitcher(tester);
      await _filterSwitcher(tester, '98');
      expect(_tile('98堂'), findsWidgets);
      await tester.tap(_tile('98堂').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(Board98Page), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('来源切换 local → SourceWorkspace(local)', (tester) async {
      _setPhone(tester);
      await _pumpHome(tester, _homeClient());
      await _openSwitcher(tester);
      await _filterSwitcher(tester, '短片');
      expect(_tile('本地短片'), findsWidgets);
      await tester.tap(_tile('本地短片').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(SourceWorkspace), findsOneWidget);
      expect(tester.widget<SourceWorkspace>(find.byType(SourceWorkspace)).source.key, 'local');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('/api/s/ui 失败 → /api/src/all enabled 过滤内置源', (tester) async {
      _setPhone(tester);
      await _pumpHome(
        tester,
        _homeClient(uiFails: true, srcAllFails: false, srcAllEnabled: ['tx', 'gal']),
      );
      await _openSwitcher(tester);
      await _filterSwitcher(tester, '糖心');
      expect(_tile('糖心'), findsWidgets);
      await _filterSwitcher(tester, '野果');
      expect(_tile('野果'), findsNothing, reason: '未在 /api/src/all enabled 列表中的源不应露出');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('/api/s/ui 与 /api/src/all 都失败 → 内置表回退（排除 myf）', (tester) async {
      _setPhone(tester);
      await _pumpHome(tester, _homeClient(uiFails: true, srcAllFails: true));
      await _openSwitcher(tester);
      await _filterSwitcher(tester, '糖心');
      expect(_tile('糖心'), findsWidgets);
      await _filterSwitcher(tester, 'MyFans');
      expect(_tile('MyFans'), findsNothing, reason: '内置回退必须排除 myf');
      await _filterSwitcher(tester, '98堂');
      expect(_tile('98堂'), findsWidgets);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('/api/s/ui 成功时使用下发目录（内置源不再出现）', (tester) async {
      _setPhone(tester);
      await _pumpHome(
        tester,
        _homeClient(
          uiFails: false,
          uiSources: [
            {
              'key': 'plugx',
              'name': '插件源X',
              'group': '插件',
              'desc': '自定义下发源',
              'tabs': [
                {'key': 'rec', 'label': '推荐'},
              ],
              'actions': ['筛选', '收藏'],
            },
          ],
        ),
      );
      await _openSwitcher(tester);
      await _filterSwitcher(tester, '插件源X');
      expect(_tile('插件源X'), findsWidgets);
      await _filterSwitcher(tester, '糖心');
      expect(_tile('糖心'), findsNothing, reason: '使用服务端下发目录时不再混入内置源');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
