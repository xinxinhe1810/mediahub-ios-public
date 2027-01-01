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

MockClient _detailClient({
  String desc = '',
  List<Map<String, dynamic>> eps = const [
    {'ep': 1, 'id': 'e1'},
    {'ep': 2, 'id': 'e2'},
    {'ep': 3, 'id': 'e3'},
  ],
  List<int> done = const [],
  List<Map<String, dynamic>>? log,
}) {
  return MockClient((req) async {
    final p = req.url.path;
    if (req.method == 'POST') {
      log?.add({
        'path': p,
        'body': req.body.isEmpty ? <String, dynamic>{} : jsonDecode(req.body),
      });
    }
    if (p == '/api/s/detail') {
      return _json({
        'id': 'v100',
        'title': '多集短剧',
        'desc': desc,
        'playable': false,
        'cover': '',
        'eps': eps,
      });
    }
    if (p == '/api/s/done_eps') return _json({'eps': done});
    if (p == '/api/taste/state') return _json({});
    if (p == '/api/taste/set') return _json({'v': 'like'});
    if (p == '/api/sub/list' || p == '/api/follow/author/list' || p == '/api/s/related') return _json(const []);
    if (p == '/api/s/download' || p == '/api/history') return _json({'ok': true});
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

  group('v5.7 详情简介 4 行折叠', () {
    testWidgets('≤4 行不显示展开按钮；>4 行显示展开，展开后可收起', (tester) async {
      _setPhone(tester);
      final tx = sources.firstWhere((s) => s.key == 'tx');
      const shortDesc = '短简介';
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
        expect(find.text(shortDesc), findsOneWidget);
        expect(find.byKey(const ValueKey('detail-desc-toggle')), findsNothing, reason: '≤4 行不显示按钮');
        expect(find.text('展开'), findsNothing);
      }, () => _detailClient(desc: shortDesc));

      final longDesc = List.generate(9, (i) => '第$i行很长很长的简介内容用于验证折叠').join('\n');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      MediaHubApi.clearDetailCache();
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
        final toggle = find.byKey(const ValueKey('detail-desc-toggle'));
        expect(toggle, findsOneWidget, reason: '>4 行显示展开按钮');
        final descFinder = find.descendant(
          of: find.byKey(const ValueKey('detail-desc')),
          matching: find.text(longDesc),
        );
        expect(tester.widget<Text>(descFinder).maxLines, 4, reason: '默认最多 4 行');
        await tester.tap(toggle);
        await tester.pump();
        expect(find.text('收起'), findsOneWidget);
        expect(tester.widget<Text>(descFinder).maxLines, isNull, reason: '展开后显示全文');
        await tester.tap(toggle);
        await tester.pump();
        expect(find.text('展开'), findsOneWidget);
        expect(tester.widget<Text>(descFinder).maxLines, 4);
      }, () => _detailClient(desc: longDesc));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.7 详情下载：已下载与只选未下载', () {
    testWidgets('部分已下载：弹层只允许选未下载集，全选只全选未下载，提交只含未下载', (tester) async {
      _setPhone(tester);
      final log = <Map<String, dynamic>>[];
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(
            source: tx,
            item: const MediaItem(id: 'v100', title: '多集短剧', cover: '', src: 'tx'),
          ),
        ));
        await tester.pump();
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }
        final btn = find.byKey(const ValueKey('detail-download-btn'));
        expect(find.descendant(of: btn, matching: find.text('下载')), findsOneWidget);
        expect(tester.widget<InkWell>(btn).onTap, isNotNull, reason: '部分已下载主按钮仍可点');
        await tester.ensureVisible(btn);
        await tester.pump();
        await tester.tap(btn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.text('选择要下载的集'), findsOneWidget);
        expect(find.text('下载已选 2 集'), findsOneWidget, reason: '默认只选未下载的 2 集');
        expect(find.text('已下载'), findsOneWidget, reason: '已下载的集有标识');
        expect(find.text('第1集'), findsOneWidget);

        // 已下载集不可勾选
        await tester.tap(find.text('第1集'));
        await tester.pump();
        expect(find.text('下载已选 2 集'), findsOneWidget, reason: '已下载集不可勾选');

        // 取消全选 → 全选 只作用于未下载集
        await tester.tap(find.text('取消全选'));
        await tester.pump();
        expect(find.text('下载已选 0 集'), findsOneWidget);
        await tester.tap(find.text('全选'));
        await tester.pump();
        expect(find.text('下载已选 2 集'), findsOneWidget, reason: '全选只全选未下载集');

        await tester.tap(find.text('下载已选 2 集'));
        await tester.pump();
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final dls = _posts(log, '/api/s/download');
        expect(dls.length, 1);
        final eps = (dls.first['eps'] as List).cast<Map>();
        expect(eps.map((e) => e['ep']).toList(), [2, 3], reason: '只提交未下载集');
      }, () => _detailClient(done: [1], log: log));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('全部已下载 / 单集已下载：主按钮显示「已下载」且不可点，不弹选择框', (tester) async {
      _setPhone(tester);
      final log = <Map<String, dynamic>>[];
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(
            source: tx,
            item: const MediaItem(id: 'v100', title: '多集短剧', cover: '', src: 'tx'),
          ),
        ));
        await tester.pump();
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }
        final btn = find.byKey(const ValueKey('detail-download-btn'));
        expect(find.descendant(of: btn, matching: find.text('已下载')), findsOneWidget);
        expect(tester.widget<InkWell>(btn).onTap, isNull, reason: '全部已下载不可再点');
        await tester.tap(btn, warnIfMissed: false);
        await tester.pump();
        expect(find.text('选择要下载的集'), findsNothing, reason: '不出现未下载为 0 的弹层');
      }, () => _detailClient(done: [1, 2, 3], log: log));
      expect(_posts(log, '/api/s/download'), isEmpty);

      // 单集已下载同样显示已下载且不可点
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      MediaHubApi.clearDetailCache();
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(
            source: tx,
            item: const MediaItem(id: 'v100', title: '单集短剧', cover: '', src: 'tx'),
          ),
        ));
        await tester.pump();
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }
        final btn = find.byKey(const ValueKey('detail-download-btn'));
        expect(find.descendant(of: btn, matching: find.text('已下载')), findsOneWidget);
        expect(tester.widget<InkWell>(btn).onTap, isNull);
      }, () => _detailClient(eps: const [
        {'ep': 1, 'id': 'e1'}
      ], done: [1], log: log));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
