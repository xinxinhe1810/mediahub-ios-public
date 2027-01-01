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
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';
import 'package:mediahub_app/services/last_route.dart';

/// v5.6 详情页：多线路切换 + 底部操作栏（喜欢/不喜欢含取消喜欢确认、追剧、关注作者、
/// 多集下载底部选择框只发选中集）。
///
/// 现状备注：多集下载弹层默认「全选所有集」（picks 初始化为 all 的 ep 集合），
/// 用户可点选取消某些集；确认后 /api/s/download 的 eps 只包含被选中的集。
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackSettings.resetForTest();
    RoutePrefs.clearMemoryCache();
    LastRouteStore.clearMemoryCache();
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    UiLayout.resetForTest();
    DetailPage.debugWarmHook = null;
  });

  tearDown(() {
    DetailPage.debugWarmHook = null;
  });

  testWidgets('多线路切换：初始线路 L1，切到线路 B 后 /api/s/m3u8 带 epid=L2', (tester) async {
    _setPhone(tester);
    DetailPage.debugWarmHook = (_) async {};
    final m3u8Epid = <String>[];
    final client = MockClient((req) async {
      final p = req.url.path;
      if (p == '/api/s/detail') {
        return _json({
          'id': 'dy1',
          'title': '多线路视频',
          'playable': true,
          'cover': '',
          'eps': [
            {'ep': 1, 'id': 'e1'},
            {'ep': 2, 'id': 'e2'},
            {'ep': 3, 'id': 'e3'},
          ],
          'lines': [
            {'id': 'L1', 'name': '线路A'},
            {'id': 'L2', 'name': '线路B'},
          ],
        });
      }
      if (p == '/api/s/m3u8') {
        m3u8Epid.add('${req.url.queryParameters['epid'] ?? ''}');
        return _json({
          'url': 'https://cdn.test/x.m3u8',
          'route': 'proxy',
          'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
        });
      }
      if (p == '/api/sub/list' || p == '/api/follow/author/list' || p == '/api/s/related') return _json([]);
      if (p == '/api/s/done_eps') return _json({'eps': const []});
      if (p == '/api/history') return _json({'ok': true});
      return _json({});
    });
    final dy = sources.firstWhere((s) => s.key == 'dy');
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(
        home: DetailPage(
          source: dy,
          item: const MediaItem(id: 'dy1', title: '多线路视频', cover: '', src: 'dy'),
        ),
      ));
      await tester.pump();
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(find.text('线路A'), findsOneWidget);
      expect(find.text('线路B'), findsOneWidget);
      expect(m3u8Epid, isNotEmpty, reason: '进详情即预热当前线路');
      expect(m3u8Epid.last, 'L1', reason: '默认选中第 1 条线路');

      await tester.ensureVisible(find.text('线路B'));
      await tester.pump();
      await tester.tap(find.text('线路B'));
      await tester.pump();
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(m3u8Epid.last, 'L2', reason: '切换线路后重新预热且带新线路 id');
    }, () => client);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('底部操作栏：喜欢→取消喜欢二次确认、不喜欢、追剧、关注作者、多集下载只发选中集', (tester) async {
    _setPhone(tester);
    final log = <Map<String, dynamic>>[];
    final client = MockClient((req) async {
      final p = req.url.path;
      if (req.method == 'POST') {
        log.add({
          'path': p,
          'body': req.body.isEmpty ? <String, dynamic>{} : jsonDecode(req.body),
        });
      }
      if (p == '/api/s/detail') {
        return _json({
          'id': 'v100',
          'title': '多集短剧',
          'playable': false,
          'cover': '',
          'author': '作者甲',
          'author_id': 'AID9',
          'eps': [
            {'ep': 1, 'id': 'e1'},
            {'ep': 2, 'id': 'e2'},
            {'ep': 3, 'id': 'e3'},
          ],
        });
      }
      if (p == '/api/taste/state') return _json({});
      if (p == '/api/taste/set') {
        final body = jsonDecode(req.body) as Map;
        return _json({'v': '${body['verdict'] ?? ''}'});
      }
      if (p == '/api/sub/list' || p == '/api/follow/author/list' || p == '/api/s/related') return _json([]);
      if (p == '/api/s/done_eps') return _json({'eps': const []});
      if (p == '/api/sub/add' || p == '/api/sub/remove' || p == '/api/follow/author/toggle') return _json({'ok': true});
      if (p == '/api/s/download') return _json({'ok': true});
      if (p == '/api/history') return _json({'ok': true});
      return _json({});
    });
    final tx = sources.firstWhere((s) => s.key == 'tx');
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(
        home: DetailPage(
          source: tx,
          item: const MediaItem(id: 'v100', title: '多集短剧', cover: '', src: 'tx'),
        ),
      ));
      await tester.pump();
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(find.text('共 3 集'), findsOneWidget);
      expect(find.text('作者甲'), findsOneWidget);

      // 1) 喜欢
      await tester.ensureVisible(find.text('喜欢'));
      await tester.pump();
      await tester.tap(find.text('喜欢'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(_posts(log, '/api/taste/set').length, 1);
      expect(_posts(log, '/api/taste/set').first['verdict'], 'like');
      expect(_posts(log, '/api/taste/set').first['src'], 'tx');
      expect(_posts(log, '/api/taste/set').first['vid'], 'v100');
      expect(find.text('已喜欢'), findsOneWidget);

      // 2) 取消喜欢：先点「保留喜欢」不发请求
      await tester.tap(find.text('已喜欢'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('保留喜欢'), findsOneWidget);
      await tester.tap(find.text('保留喜欢'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(_posts(log, '/api/taste/set').length, 1, reason: '保留喜欢不得发取消请求');

      // 再点「取消喜欢」确认 → 发 verdict="" + confirmed=true
      await tester.tap(find.text('已喜欢'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('取消喜欢'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(_posts(log, '/api/taste/set').length, 2);
      expect(_posts(log, '/api/taste/set')[1]['verdict'], '');
      expect(_posts(log, '/api/taste/set')[1]['confirmed'], true);
      expect(find.text('喜欢'), findsOneWidget);

      // 3) 不喜欢
      await tester.ensureVisible(find.text('不喜欢'));
      await tester.pump();
      await tester.tap(find.text('不喜欢'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(_posts(log, '/api/taste/set').last['verdict'], 'ban');
      expect(find.text('已不喜欢'), findsOneWidget);

      // 4) 追剧 / 取消追剧
      await tester.ensureVisible(find.text('追剧'));
      await tester.pump();
      await tester.tap(find.text('追剧'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(_posts(log, '/api/sub/add').length, 1);
      expect(_posts(log, '/api/sub/add').first['src'], 'tx');
      expect(_posts(log, '/api/sub/add').first['vid'], 'v100');
      expect(find.text('已追剧'), findsOneWidget);
      await tester.tap(find.text('已追剧'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(_posts(log, '/api/sub/remove').length, 1);
      expect(_posts(log, '/api/sub/remove').first['vid'], 'v100');
      expect(find.text('追剧'), findsOneWidget);

      // 5) 关注作者
      await tester.ensureVisible(find.text('关注作者'));
      await tester.pump();
      await tester.tap(find.text('关注作者'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(_posts(log, '/api/follow/author/toggle').length, 1);
      expect(_posts(log, '/api/follow/author/toggle').first['src'], 'tx');
      expect(_posts(log, '/api/follow/author/toggle').first['aid'], 'AID9');
      expect(_posts(log, '/api/follow/author/toggle').first['name'], '作者甲');
      expect(find.text('已关注作者'), findsOneWidget);

      // 6) 多集下载：现状默认全选 3 集；取消第 2 集后只发 1、3
      await tester.ensureVisible(find.text('下载'));
      await tester.pump();
      await tester.tap(find.text('下载'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('选择要下载的集'), findsOneWidget);
      expect(find.text('下载已选 3 集'), findsOneWidget, reason: '现状：多集下载弹层默认全选所有集');
      await tester.tap(find.text('第2集'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('下载已选 2 集'), findsOneWidget);
      await tester.tap(find.text('下载已选 2 集'));
      await tester.pump();
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(_posts(log, '/api/s/download').length, 1);
      final dl = _posts(log, '/api/s/download').first;
      expect(dl['src'], 'tx');
      expect(dl['id'], 'v100');
      final eps = (dl['eps'] as List).cast<Map>();
      expect(eps.map((e) => e['ep']).toList(), [1, 3], reason: '只发选中的集（第 2 集已取消）');
      expect(eps.map((e) => e['id']).toList(), ['e1', 'e3']);
    }, () => client);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });
}
