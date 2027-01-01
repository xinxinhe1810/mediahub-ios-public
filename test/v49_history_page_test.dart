import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/models/history_item.dart';
import 'package:mediahub_app/models/models.dart';
import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/screens/history_page.dart';
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/screens/profile_page.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';

MhVideoController _fakeCtrl({double durSec = 100, double posSec = 0}) {
  final c = MhVideoController.networkUrl(Uri.parse('https://example.test/v.m3u8'));
  c.value.isInitialized = true;
  c.value.isPlaying = true;
  c.value.duration = Duration(milliseconds: (durSec * 1000).round());
  c.value.position = Duration(milliseconds: (posSec * 1000).round());
  c.value.size = const Size(1920, 1080);
  return c;
}

http.Response _json(dynamic body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );

Map<String, dynamic> _rec({
  String src = 'tx',
  String id = 'v1',
  String title = '测试影片',
  int ep = 3,
  num progress = 42,
  num duration = 100,
  int ts = 0,
}) =>
    {
      'src': src,
      'id': id,
      'title': title,
      'cover': 'https://cdn.test/cover.jpg',
      'ep': ep,
      'progress': progress,
      'duration': duration,
      'kind': 'video',
      'ts': ts,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackSettings.resetForTest();
    RoutePrefs.clearMemoryCache();
    MediaHubApi.clearDetailCache();
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
    DetailPage.debugWarmHook = null;
  });

  tearDown(() {
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
    DetailPage.debugWarmHook = null;
  });

  group('v4.9 观看记录', () {
    test('相对时间文案：今天/昨天/N 天前/日期', () {
      final now = DateTime(2026, 1, 10, 20, 0);
      int ts(DateTime t) => t.millisecondsSinceEpoch ~/ 1000;
      expect(formatHistoryTime(ts(DateTime(2026, 1, 10, 14, 2)), now: now), '今天 14:02');
      expect(formatHistoryTime(ts(DateTime(2026, 1, 9, 9, 5)), now: now), '昨天 09:05');
      expect(formatHistoryTime(ts(DateTime(2026, 1, 7, 10, 0)), now: now), '3 天前');
      expect(formatHistoryTime(ts(DateTime(2025, 12, 25, 10, 0)), now: now), '2025-12-25');
    });

    testWidgets('空态渲染：还没有观看记录，去逛逛', (tester) async {
      final client = MockClient((req) async {
        if (req.url.path == '/api/history') return _json({'items': const [], 'total': 0});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: HistoryPage(clock: () => DateTime(2026, 1, 10, 20))));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.text('还没有观看记录，去逛逛'), findsOneWidget);
        expect(find.text('观看记录'), findsOneWidget);
      }, () => client);
    });

    testWidgets('条目渲染（封面/标题/源名/集数进度/相对时间）且点击进详情', (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final now = DateTime(2026, 1, 10, 16, 0);
      final ts = DateTime(2026, 1, 10, 14, 2).millisecondsSinceEpoch ~/ 1000;
      final client = MockClient((req) async {
        if (req.url.path == '/api/history') {
          return _json({'items': [_rec(ts: ts)], 'total': 1});
        }
        if (req.url.path == '/api/s/detail') {
          return _json({'id': 'v1', 'title': '详情标题', 'cover': 'https://cdn.test/c.jpg', 'playable': false});
        }
        return _json({});
      });
      DetailPage.debugWarmHook = (_) async {};
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: HistoryPage(clock: () => now)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.text('测试影片'), findsOneWidget);
        expect(find.textContaining('糖心'), findsOneWidget);
        expect(find.textContaining('第 3 集'), findsOneWidget);
        expect(find.textContaining('42%'), findsOneWidget);
        expect(find.text('今天 14:02'), findsOneWidget);

        await tester.tap(find.text('测试影片'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(DetailPage), findsOneWidget);
        final page = tester.widget<DetailPage>(find.byType(DetailPage));
        expect(page.source.key, 'tx');
        expect(page.item.id, 'v1');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('清空：确认弹窗 → DELETE ?all=1 → 刷新为空态', (tester) async {
      var items = <Map<String, dynamic>>[_rec(ts: 1768000000)];
      final deleteQueries = <Map<String, String>>[];
      final client = MockClient((req) async {
        if (req.url.path == '/api/history' && req.method == 'DELETE') {
          deleteQueries.add(Map<String, String>.from(req.url.queryParameters));
          items = [];
          return _json({'ok': true});
        }
        if (req.url.path == '/api/history' && req.method == 'GET') {
          return _json({'items': items, 'total': items.length});
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: HistoryPage(clock: () => DateTime(2026, 1, 10, 20))));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.text('测试影片'), findsOneWidget);

        await tester.tap(find.text('清空'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('清空观看记录'), findsOneWidget);
        expect(find.textContaining('确定清空全部观看记录'), findsOneWidget);

        await tester.tap(find.widgetWithText(FilledButton, '清空'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pump(const Duration(milliseconds: 80));
        expect(deleteQueries.length, 1);
        expect(deleteQueries.first['all'], '1');
        expect(find.text('还没有观看记录，去逛逛'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('详情打开成功时 POST /api/history 记录观看', (tester) async {
      final bodies = <Map<String, dynamic>>[];
      final client = MockClient((req) async {
        if (req.url.path == '/api/history' && req.method == 'POST') {
          bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
          return _json({'ok': true});
        }
        if (req.url.path == '/api/s/detail') {
          return _json({
            'id': '9001',
            'title': '详情标题',
            'cover': 'https://cdn.test/detail.jpg',
            'playable': false,
          });
        }
        return _json({});
      });
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(source: tx, item: const MediaItem(id: '9001', title: '列表标题', cover: '/list.jpg', src: 'tx')),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(bodies, isNotEmpty);
        final b = bodies.last;
        expect(b['src'], 'tx');
        expect(b['id'], '9001');
        expect(b['title'], '详情标题');
        expect(b['cover'], 'https://cdn.test/detail.jpg');
        expect(b['ep'], 1);
        expect(b['kind'], 'video');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('播放器起播时 POST /api/history 记录观看', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final bodies = <Map<String, dynamic>>[];
      final client = MockClient((req) async {
        if (req.url.path == '/api/history' && req.method == 'POST') {
          bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
          return _json({'ok': true});
        }
        return _json({});
      });
      PlayerPage.debugControllerFactory = (_, __, ___) => _fakeCtrl();
      PlayerPage.debugInitializeHook = (_) async {};
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: PlayerPage(
            url: 'https://example.test/v.m3u8',
            title: '播放标题',
            sourceName: '糖心',
            src: 'tx',
            id: '9002',
            cover: 'https://cdn.test/player.jpg',
            initialEp: 2,
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        await tester.pump(const Duration(milliseconds: 60));
        expect(bodies, isNotEmpty);
        final b = bodies.last;
        expect(b['src'], 'tx');
        expect(b['id'], '9002');
        expect(b['title'], '播放标题');
        expect(b['cover'], 'https://cdn.test/player.jpg');
        expect(b['ep'], 2);
        expect(b['kind'], 'video');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('我的页：账本入口已移除，替换为观看记录（Icons.history_rounded）', (tester) async {
      tester.view.physicalSize = const Size(400, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(const MaterialApp(home: ProfilePage()));
      await tester.pump();
      expect(find.text('账本'), findsNothing);
      expect(find.text('观看记录'), findsOneWidget);
      expect(find.byIcon(Icons.history_rounded), findsOneWidget);
    });
  });
}
