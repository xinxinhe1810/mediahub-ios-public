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
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/reason_text.dart';
import 'package:mediahub_app/services/route_prefs.dart';

http.Response _json(dynamic body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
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
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
    DetailPage.debugWarmHook = null;
  });

  group('v5.3 reason 字段解析与文案', () {
    test('MediaDetail reason/fetching/retryable 解析 + 具体文案', () {
      final fetching = MediaDetail.fromJson({
        'id': '1', 'title': 't', 'reason': 'fetching', 'fetching': true, 'retryable': true, 'transient': true,
      });
      expect(fetching.reason, 'fetching');
      expect(fetching.fetching, isTrue);
      expect(fetching.canRetry, isTrue);
      expect(fetching.noticeText, contains('正在从源站抓取'));

      final nf = MediaDetail.fromJson({'id': '2', 'reason': 'not_found', 'offline': true});
      expect(nf.noticeText, contains('找不到这条内容'));
      expect(nf.canRetry, isFalse);

      final to = MediaDetail.fromJson({'id': '3', 'reason': 'timeout', 'transient': true, 'retryable': true});
      expect(to.noticeText, contains('超时'));
      expect(to.canRetry, isTrue);

      final ue = MediaDetail.fromJson({'id': '4', 'reason': 'upstream_error', 'transient': true});
      expect(ue.noticeText, contains('源站服务异常'));

      final net = MediaDetail.fromJson({'id': '5', 'reason': 'network', 'transient': true});
      expect(net.noticeText, contains('网络不可达'));

      final pe = MediaDetail.fromJson({'id': '6', 'reason': 'parse_error', 'transient': true});
      expect(pe.noticeText, contains('结构'));
    });

    test('ListResult 空态原因文案', () {
      const fetching = ListResult([], false, reason: 'fetching', notice: '', fetching: true, retryable: true);
      expect(fetching.noticeText, contains('正在从源站抓取'));
      expect(fetching.canRetry, isTrue);

      const ue = ListResult([], false, reason: 'upstream_error', notice: '源站服务异常（HTTP 503），请稍后重试');
      expect(ue.noticeText, contains('HTTP 503'));

      const plain = ListResult([], false);
      expect(plain.noticeText, isEmpty);
    });

    test('playReasonNotice 区分各原因', () {
      expect(playReasonNotice('timeout'), contains('超时'));
      expect(playReasonNotice('network'), contains('网络不可达'));
      expect(playReasonNotice('upstream_error'), contains('源站服务异常'));
      expect(playReasonNotice('local_missing'), contains('本地文件缺失'));
      expect(playReasonNotice('no_play'), contains('不支持播放'));
    });
  });

  group('v5.3 详情页失败原因展示', () {
    Future<int Function()> pumpDetail(
      WidgetTester tester, {
      required Map<String, dynamic> detail,
      required String id,
    }) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var hits = 0;
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') {
          hits++;
          return _json(detail);
        }
        if (p == '/api/sub/list' || p == '/api/follow/author/list') return _json([]);
        if (p == '/api/s/done_eps') return _json({'eps': []});
        return _json({});
      });
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(key: ValueKey('detail-$id'), source: tx, item: MediaItem(id: id, title: '列表标题', cover: '', src: 'tx', desc: '列表简介')),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pump(const Duration(milliseconds: 20));
      }, () => client);
      return () => hits;
    }

    testWidgets('fetching/not_found/timeout/upstream_error/network 显示具体文案', (tester) async {
      final cases = <Map<String, dynamic>, String>{
        {'reason': 'fetching', 'fetching': true, 'retryable': true, 'transient': true}: '正在从源站抓取',
        {'reason': 'not_found', 'offline': true, 'retryable': false}: '找不到这条内容',
        {'reason': 'timeout', 'transient': true, 'retryable': true}: '响应超时',
        {'reason': 'upstream_error', 'transient': true, 'notice': '源站服务异常（HTTP 503），请稍后重试'}: 'HTTP 503',
        {'reason': 'network', 'transient': true}: '网络不可达',
      };
      var i = 0;
      for (final e in cases.entries) {
        i++;
        await pumpDetail(tester, id: 'r$i', detail: {
          'id': 'r$i',
          'title': '标题$i',
          'playable': false,
          'eps': [],
          'imgs': [],
          ...e.key,
        });
        expect(find.textContaining(e.value), findsWidgets, reason: '${e.key['reason']} 应显示具体原因');
        expect(find.text('源站暂时无法访问，请稍后再试'), findsNothing);
        expect(find.textContaining('源站暂时无法访问'), findsNothing);
      }
    });

    testWidgets('不可用态：not_found 不显示重试，timeout 显示重试', (tester) async {
      await pumpDetail(tester, id: 'n1', detail: {
        'id': 'n1', 'title': '', 'eps': [], 'imgs': [], 'offline': true, 'reason': 'not_found',
        'notice': '源站找不到这条内容（可能已下架）', 'retryable': false,
      });
      expect(find.textContaining('找不到这条内容'), findsWidgets);
      expect(find.byKey(const ValueKey('detail-retry')), findsNothing);

      await pumpDetail(tester, id: 't1', detail: {
        'id': 't1', 'title': '', 'eps': [], 'imgs': [], 'transient': true, 'reason': 'timeout',
        'notice': '源站响应超时，请稍后重试', 'retryable': true,
      });
      expect(find.textContaining('响应超时'), findsWidgets);
      expect(find.byKey(const ValueKey('detail-retry')), findsOneWidget);
    });

    testWidgets('fetching 4 秒后自动重试一次（只一次）', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var hits = 0;
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') {
          hits++;
          return _json({
            'id': 'f1', 'title': '抓取中', 'eps': [], 'imgs': [], 'playable': false,
            'reason': 'fetching', 'fetching': true, 'retryable': true, 'transient': true,
            'notice': '正在从源站抓取，请稍后重试',
          });
        }
        if (p == '/api/sub/list' || p == '/api/follow/author/list') return _json([]);
        if (p == '/api/s/done_eps') return _json({'eps': []});
        return _json({});
      });
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(key: const ValueKey('detail-f1'), source: tx, item: const MediaItem(id: 'f1', title: '列表标题', cover: '', src: 'tx', desc: '列表简介')),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pump(const Duration(milliseconds: 20));
        expect(hits, 1);
        await tester.pump(const Duration(seconds: 5));
        await tester.pump(const Duration(milliseconds: 100));
        expect(hits, 2, reason: 'fetching 4 秒后自动重试一次');
        await tester.pump(const Duration(seconds: 8));
        await tester.pump(const Duration(milliseconds: 100));
        expect(hits, 2, reason: '自动重试只做一次，避免循环');
      }, () => client);
    });
  });
}
