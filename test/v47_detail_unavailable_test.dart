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

  tearDown(() {
    DetailPage.debugWarmHook = null;
  });

  group('v4.7 MediaDetail 不可看字段解析', () {
    test('locked 字符串/布尔、locked_reason、offline/transient/notice/paid/unplayable_reason', () {
      final login = MediaDetail.fromJson({
        'id': '1',
        'title': 't',
        'locked': 'login',
        'playable': true,
      });
      expect(login.locked, isTrue);
      expect(login.lockedKind, 'login');
      expect(login.lockedLabel, '源站需登录后查看');
      expect(login.blocked, isTrue);

      final vip = MediaDetail.fromJson({'id': '2', 'locked': 'vip'});
      expect(vip.lockedLabel, '需 VIP 查看');

      final pay = MediaDetail.fromJson({'id': '3', 'locked': 'pay', 'paid': true});
      expect(pay.lockedLabel, '付费解锁后可查看');
      expect(pay.paidVideo, isTrue);

      final reason = MediaDetail.fromJson({'id': '4', 'locked': true, 'locked_reason': '积分不足，需 20 积分'});
      expect(reason.locked, isTrue);
      expect(reason.lockedLabel, '积分不足，需 20 积分');

      final plain = MediaDetail.fromJson({'id': '5', 'locked': true});
      expect(plain.lockedLabel, '付费视频 · 不可播');

      final unplayable = MediaDetail.fromJson({'id': '6', 'unplayable_reason': '付费视频'});
      expect(unplayable.paidVideo, isTrue);
      expect(unplayable.blocked, isTrue);

      final off = MediaDetail.fromJson({'id': '7', 'offline': true, 'offline_reason': '版权下架'});
      expect(off.offline, isTrue);
      expect(off.offlineReason, '版权下架');
      expect(off.noticeText, '源站找不到这条内容（可能已下架）');

      final tr = MediaDetail.fromJson({'id': '8', 'transient': true});
      expect(tr.transient, isTrue);
      expect(tr.noticeText, '源站服务异常，请稍后重试');

      final noticeFirst = MediaDetail.fromJson({'id': '9', 'notice': '自定义提示', 'offline': true});
      expect(noticeFirst.noticeText, '自定义提示');

      final normal = MediaDetail.fromJson({'id': '10', 'playable': true, 'locked': false, 'offline': false});
      expect(normal.blocked, isFalse);
      expect(normal.noticeText, isEmpty);
    });
  });

  group('v4.7 详情页不可看状态', () {
    Future<void> pumpDetail(
      WidgetTester tester, {
      required Map<String, dynamic> detail,
      required String id,
      required void Function() onM3u8,
      required void Function(PlayInfo info) onWarm,
    }) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      DetailPage.debugWarmHook = (info) async => onWarm(info);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') return _json(detail);
        if (p == '/api/s/m3u8') {
          onM3u8();
          return _json({
            'url': 'https://cdn.test/x.m3u8',
            'route': 'direct',
            'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
          });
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
    }

    Future<void> expectBlockedPlay(WidgetTester tester, String toast) async {
      expect(find.byType(PlayerPage), findsNothing);
      expect(find.text('⚡ 预加载中'), findsNothing);
      expect(find.text('⚡ 可立即播放'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('detail-play-btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.byType(PlayerPage), findsNothing, reason: '禁播态不得进入播放器');
      expect(
        find.descendant(of: find.byType(SnackBar), matching: find.text(toast)),
        findsOneWidget,
        reason: '点击播放只吐 toast',
      );
    }

    testWidgets('locked(login)：锁文案 + 禁播 toast + 不预热', (tester) async {
      var m3u8Hits = 0;
      var warmCalls = 0;
      await pumpDetail(tester,
          id: '5001',
          detail: {
            'id': '5001',
            'title': '锁定视频',
            'playable': true,
            'locked': 'login',
            'eps': [
              {'id': 'e1', 'ep': 1}
            ],
            'lines': [
              {'id': 'L1', 'name': '线路1'}
            ],
          },
          onM3u8: () => m3u8Hits++,
          onWarm: (_) => warmCalls++);

      expect(find.text('源站需登录后查看'), findsWidgets);
      expect(m3u8Hits, 0, reason: '锁定态不解析 playInfo');
      expect(warmCalls, 0, reason: '锁定态不预热');
      await expectBlockedPlay(tester, '源站需登录后查看，当前不可播');
    });

    testWidgets('locked_reason 优先 + vip/pay/默认文案', (tester) async {
      final labels = <Map<String, dynamic>, String>{
        {'locked': 'vip'}: '需 VIP 查看',
        {'locked': 'pay'}: '付费解锁后可查看',
        {'locked': true}: '付费视频 · 不可播',
        {'locked': 'pay', 'locked_reason': '需 50 积分解锁'}: '需 50 积分解锁',
      };
      var seq = 0;
      for (final e in labels.entries) {
        seq++;
        final id = '510$seq';
        var m3u8Hits = 0;
        var warmCalls = 0;
        await pumpDetail(tester,
            id: id,
            detail: {
              'id': id,
              'title': '付费视频',
              'playable': true,
              ...e.key,
            },
            onM3u8: () => m3u8Hits++,
            onWarm: (_) => warmCalls++);
        expect(find.text(e.value), findsWidgets);
        expect(m3u8Hits, 0);
        expect(warmCalls, 0);
      }
    });

    testWidgets('offline：下架提示条 + 禁播 toast + 不预热', (tester) async {
      var m3u8Hits = 0;
      var warmCalls = 0;
      await pumpDetail(tester,
          id: '5002',
          detail: {
            'id': '5002',
            'title': '已下架视频',
            'playable': true,
            'offline': true,
            'offline_reason': '源站删除',
            'eps': [
              {'id': 'e1', 'ep': 1}
            ],
          },
          onM3u8: () => m3u8Hits++,
          onWarm: (_) => warmCalls++);

      expect(find.text('源站找不到这条内容（可能已下架）'), findsOneWidget);
      expect(find.byKey(const ValueKey('detail-notice')), findsOneWidget);
      expect(m3u8Hits, 0);
      expect(warmCalls, 0);
      await expectBlockedPlay(tester, '源站找不到这条内容（可能已下架）');
    });

    testWidgets('transient：提示条 + 重试 + 禁播 toast + 不预热', (tester) async {
      var m3u8Hits = 0;
      var warmCalls = 0;
      await pumpDetail(tester,
          id: '5003',
          detail: {
            'id': '5003',
            'title': '暂时不可达视频',
            'playable': true,
            'transient': true,
            'eps': [
              {'id': 'e1', 'ep': 1}
            ],
          },
          onM3u8: () => m3u8Hits++,
          onWarm: (_) => warmCalls++);

      expect(find.text('源站服务异常，请稍后重试'), findsOneWidget);
      expect(find.byKey(const ValueKey('detail-notice-retry')), findsOneWidget);
      expect(m3u8Hits, 0);
      expect(warmCalls, 0);
      await expectBlockedPlay(tester, '源站服务异常，请稍后重试');
    });

    testWidgets('notice 优先于 offline/transient 兜底文案', (tester) async {
      await pumpDetail(tester,
          id: '5004',
          detail: {
            'id': '5004',
            'title': '提示优先',
            'playable': true,
            'transient': true,
            'notice': '源站维护中，预计 10 分钟恢复',
          },
          onM3u8: () {},
          onWarm: (_) {});

      expect(find.text('源站维护中，预计 10 分钟恢复'), findsOneWidget);
      expect(find.text('源站暂时无法访问，请稍后再试'), findsNothing);
    });

    testWidgets('解析失败/源站不可达：保留列表预填 + 提示条 + 重试，不是空页', (tester) async {
      await pumpDetail(tester,
          id: '5005',
          detail: {
            'id': '5005',
            'title': '',
            'transient': true,
            'error': '源站超时',
            'eps': [],
            'imgs': [],
          },
          onM3u8: () {},
          onWarm: (_) {});

      expect(find.text('列表标题'), findsOneWidget, reason: '保留列表预填标题');
      expect(find.text('列表简介'), findsOneWidget, reason: '保留列表预填简介');
      expect(find.byKey(const ValueKey('detail-notice')), findsOneWidget);
      expect(find.text('源站服务异常，请稍后重试'), findsOneWidget);
      expect(find.byKey(const ValueKey('detail-retry')), findsOneWidget);
    });

    testWidgets('正常态不受影响：仍预加载并可直接进播放器', (tester) async {
      var m3u8Hits = 0;
      var warmCalls = 0;
      await pumpDetail(tester,
          id: '5006',
          detail: {
            'id': '5006',
            'title': '正常视频',
            'playable': true,
            'eps': [
              {'id': 'e1', 'ep': 1}
            ],
            'lines': [
              {'id': 'L1', 'name': '线路1'}
            ],
          },
          onM3u8: () => m3u8Hits++,
          onWarm: (_) => warmCalls++);

      expect(m3u8Hits, 1, reason: '正常态进页预加载');
      expect(warmCalls, 1);
      expect(find.text('可播放'), findsNothing, reason: 'v5.17 起详情页不再显示可播放标签');
      expect(find.text('立即播放'), findsOneWidget);
      expect(find.byKey(const ValueKey('detail-notice')), findsNothing);
    });
  });
}
