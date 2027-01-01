import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/screens/favorites_page.dart';
import 'package:mediahub_app/screens/source_workspace.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';
import 'package:mediahub_app/theme/tokens.dart';
import 'package:mediahub_app/widgets/feed_view.dart';

http.Response _json(Object? body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );

Future<void> _settle(WidgetTester tester, {int rounds = 4}) async {
  await tester.pump();
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackSettings.resetForTest();
    RoutePrefs.clearMemoryCache();
    UiLayout.resetForTest();
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    FeedView.debugControllerFactory = null;
    FeedView.debugPreloadAlive = 0;
    FeedView.debugPreloadPeak = 0;
  });

  tearDown(() {
    FeedView.debugControllerFactory = null;
    FeedView.debugPreloadAlive = 0;
    FeedView.debugPreloadPeak = 0;
  });

  MockClient _client({List<String>? kinds}) {
    return MockClient((req) async {
      final p = req.url.path;
      if (p == '/api/s/list') {
        kinds?.add(req.url.queryParameters['kind'] ?? '');
        return _json({'items': const [], 'has_more': false});
      }
      if (p == '/api/rec/feed') return _json({'items': const []});
      if (p == '/api/taste/bans') return _json(const []);
      if (p == '/api/taste/list') return _json({'items': const [], 'total': 0});
      if (p == '/api/ui/layout') return _json({});
      if (p == '/api/nav/config') return _json({});
      return _json({});
    });
  }

  testWidgets('v5.12 ④ 有 rec 源底栏固定为 推荐/列表/收藏/我的，顺序与选中态正确', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final tx = sources.firstWhere((s) => s.key == 'tx');
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: tx, onOpenSwitcher: () {})));
      await _settle(tester);

      final rec = find.byKey(const ValueKey('source-bottom-tab-rec'));
      final list = find.byKey(const ValueKey('source-bottom-tab-list'));
      final fav = find.byKey(const ValueKey('source-bottom-action-收藏'));
      final me = find.byKey(const ValueKey('source-bottom-action-我的'));
      expect(rec, findsOneWidget);
      expect(list, findsOneWidget);
      expect(fav, findsOneWidget);
      expect(me, findsOneWidget);
      expect(find.byKey(const ValueKey('source-bottom-action-追更')), findsNothing);
      expect(find.byKey(const ValueKey('source-bottom-action-下载')), findsNothing);

      final x0 = tester.getCenter(rec).dx;
      final x1 = tester.getCenter(list).dx;
      final x2 = tester.getCenter(fav).dx;
      final x3 = tester.getCenter(me).dx;
      expect(x0 < x1 && x1 < x2 && x2 < x3, isTrue, reason: '固定顺序 推荐｜列表｜收藏｜我的');

      // 初始推荐选中，列表未选中
      final recText = tester.widget<Text>(find.descendant(of: rec, matching: find.text('推荐')));
      final listText0 = tester.widget<Text>(find.descendant(of: list, matching: find.text('列表')));
      expect(recText.style?.fontWeight, FontWeight.w700, reason: '推荐选中');
      expect(listText0.style?.fontWeight, FontWeight.w600, reason: '列表初始未选中');

      // 点列表 → 列表选中
      await tester.tap(list);
      await _settle(tester);
      final recText1 = tester.widget<Text>(find.descendant(of: rec, matching: find.text('推荐')));
      final listText1 = tester.widget<Text>(find.descendant(of: list, matching: find.text('列表')));
      expect(listText1.style?.fontWeight, FontWeight.w700, reason: '列表模式选中');
      expect(recText1.style?.fontWeight, FontWeight.w600);
    }, () => _client());
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('v5.12 ④ 无 rec 源底栏为 列表/收藏/我的 且列表默认选中，点列表保持当前 tab', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final kinds = <String>[];
    final hl = sources.firstWhere((s) => s.key == 'hl');
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: hl, onOpenSwitcher: () {})));
      await _settle(tester);

      expect(find.byKey(const ValueKey('source-bottom-tab-rec')), findsNothing, reason: '无 rec 源不显示推荐');
      final list = find.byKey(const ValueKey('source-bottom-tab-list'));
      final fav = find.byKey(const ValueKey('source-bottom-action-收藏'));
      final me = find.byKey(const ValueKey('source-bottom-action-我的'));
      expect(list, findsOneWidget, reason: '无 rec 源也显示列表');
      expect(fav, findsOneWidget);
      expect(me, findsOneWidget);
      final listText = tester.widget<Text>(find.descendant(of: list, matching: find.text('列表')));
      expect(listText.style?.fontWeight, FontWeight.w700, reason: '无 rec 源列表默认选中');
      expect(listText.style?.color, AppColors.brand, reason: '选中态样式与有 rec 源列表态一致');

      final before = List<String>.from(kinds);
      final lastKindBefore = kinds.isNotEmpty ? kinds.last : null;
      await tester.tap(list);
      await _settle(tester);
      expect(kinds.length, before.length, reason: '点列表保持当前 tab，不重新请求');
      if (lastKindBefore != null) expect(kinds.last, lastKindBefore);
      final listText2 = tester.widget<Text>(find.descendant(of: list, matching: find.text('列表')));
      expect(listText2.style?.fontWeight, FontWeight.w700, reason: '点击后仍保持选中');
    }, () => _client(kinds: kinds));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('v5.12 ④ 短剧/图集底栏不再出现追更/下载；点收藏统一进 FavoritesPage', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final hg = sources.firstWhere((s) => s.key == 'hg');
    final cpt = sources.firstWhere((s) => s.key == 'cpt');

    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: hg, onOpenSwitcher: () {})));
      await _settle(tester);
      expect(find.byKey(const ValueKey('source-bottom-action-追更')), findsNothing, reason: '短剧追更不占底栏');
      expect(find.text('追更'), findsNothing);
      expect(find.byKey(const ValueKey('source-bottom-tab-rec')), findsOneWidget);
      expect(find.byKey(const ValueKey('source-bottom-tab-list')), findsOneWidget);
      expect(find.byKey(const ValueKey('source-bottom-action-收藏')), findsOneWidget);
      expect(find.byKey(const ValueKey('source-bottom-action-我的')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('source-bottom-action-收藏')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(FavoritesPage), findsOneWidget, reason: '短剧收藏进 FavoritesPage');
      Navigator.of(tester.element(find.byType(FavoritesPage))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: cpt, onOpenSwitcher: () {})));
      await _settle(tester);
      expect(find.byKey(const ValueKey('source-bottom-action-下载')), findsNothing, reason: '图集下载不占底栏');
      expect(find.text('下载'), findsNothing);
      expect(find.byKey(const ValueKey('source-bottom-tab-list')), findsOneWidget);
      expect(find.byKey(const ValueKey('source-bottom-action-收藏')), findsOneWidget);
      expect(find.byKey(const ValueKey('source-bottom-action-我的')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('source-bottom-action-收藏')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(FavoritesPage), findsOneWidget, reason: '图集收藏进 FavoritesPage');
    }, () => _client());

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
