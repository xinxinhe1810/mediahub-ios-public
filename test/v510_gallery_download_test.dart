import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/models/models.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/screens/favorites_page.dart';
import 'package:mediahub_app/screens/source_workspace.dart';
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

List<Map<String, dynamic>> _posts(List<Map<String, dynamic>> log, String path) =>
    log.where((e) => e['path'] == path).map((e) => (e['body'] as Map).cast<String, dynamic>()).toList();

/// 纯图集详情 mock：无 eps、不可播、有 imgs。
MockClient _galleryDetailClient({
  required List<Map<String, dynamic>> log,
  Map<String, dynamic>? downloadResp,
}) {
  return MockClient((req) async {
    final p = req.url.path;
    if (req.method == 'POST') {
      log.add({
        'path': p,
        'body': req.body.isEmpty ? <String, dynamic>{} : jsonDecode(req.body),
      });
    }
    if (p == '/api/s/detail') {
      return _json({
        'id': 'g100',
        'title': 'Cosplay 图集',
        'desc': '',
        'playable': false,
        'cover': '',
        'eps': const [],
        'imgs': ['https://img.example.com/1.jpg', 'https://img.example.com/2.jpg'],
      });
    }
    if (p == '/api/s/done_eps') return _json({'eps': const []});
    if (p == '/api/taste/state') return _json({});
    if (p == '/api/sub/list' || p == '/api/follow/author/list' || p == '/api/s/related') return _json(const []);
    if (p == '/api/s/download') return _json(downloadResp ?? {'ok': true, 'id': 'job-g1'});
    if (p == '/api/history') return _json({'ok': true});
    if (p == '/api/ui/layout') return _json({});
    return _json({});
  });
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

  group('v5.10 纯图集详情下载', () {
    testWidgets('cpt 纯图集点下载 → POST /api/s/download（eps 为空）并提示已加入下载队列', (tester) async {
      _setPhone(tester);
      final cpt = sources.firstWhere((s) => s.key == 'cpt');
      final log = <Map<String, dynamic>>[];
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(
            source: cpt,
            item: const MediaItem(id: 'g100', title: 'Cosplay 图集', cover: '', src: 'cpt', type: 'gallery'),
          ),
        ));
        await tester.pump();
        for (var i = 0; i < 3; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }
        expect(find.text('图集 2 张'), findsWidgets);

        final btn = find.byKey(const ValueKey('detail-download-btn'));
        expect(btn, findsOneWidget, reason: '纯图集详情应保留下载按钮');
        await tester.ensureVisible(btn);
        await tester.tap(btn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        final posts = _posts(log, '/api/s/download');
        expect(posts.length, 1, reason: '点下载必须真实请求后端');
        expect(posts.first['src'], 'cpt');
        expect(posts.first['id'], 'g100');
        expect(posts.first['title'], 'Cosplay 图集');
        expect(posts.first['eps'], isEmpty, reason: '图集下载 eps 为空数组');
        expect(find.text('已加入下载队列'), findsOneWidget);
      }, () => _galleryDetailClient(log: log));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('后端返回失败 → 提示后端 msg', (tester) async {
      _setPhone(tester);
      final cpt = sources.firstWhere((s) => s.key == 'cpt');
      final log = <Map<String, dynamic>>[];
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(
            source: cpt,
            item: const MediaItem(id: 'g100', title: 'Cosplay 图集', cover: '', src: 'cpt', type: 'gallery'),
          ),
        ));
        await tester.pump();
        for (var i = 0; i < 3; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }
        final btn = find.byKey(const ValueKey('detail-download-btn'));
        await tester.ensureVisible(btn);
        await tester.tap(btn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        expect(_posts(log, '/api/s/download').length, 1);
        expect(find.text('该图集暂不支持下载'), findsOneWidget);
        expect(find.text('已加入下载队列'), findsNothing);
      }, () => _galleryDetailClient(log: log, downloadResp: {'ok': false, 'msg': '该图集暂不支持下载'}));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.12 单源底部收敛（图集不占下载 tab）', () {
    testWidgets('cpt 底栏为 列表/收藏/我的，不再有下载；点收藏进 FavoritesPage', (tester) async {
      _setPhone(tester);
      final cpt = sources.firstWhere((s) => s.key == 'cpt');
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/list') return _json({'items': const [], 'has_more': false});
        if (p == '/api/taste/list') return _json({'items': const [], 'total': 0});
        if (p == '/api/ui/layout') return _json({});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: cpt, onOpenSwitcher: () {})));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        expect(find.byKey(const ValueKey('source-bottom-action-下载')), findsNothing,
            reason: '图集下载不再占底栏');
        expect(find.byKey(const ValueKey('source-bottom-action-追更')), findsNothing);
        expect(find.byKey(const ValueKey('source-bottom-tab-list')), findsOneWidget);
        expect(find.byKey(const ValueKey('source-bottom-action-收藏')), findsOneWidget);
        expect(find.byKey(const ValueKey('source-bottom-action-我的')), findsOneWidget);
        expect(find.text('追更'), findsNothing);
        expect(find.text('下载'), findsNothing);

        await tester.tap(find.byKey(const ValueKey('source-bottom-action-收藏')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(FavoritesPage), findsOneWidget, reason: '底栏收藏统一进 FavoritesPage');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
