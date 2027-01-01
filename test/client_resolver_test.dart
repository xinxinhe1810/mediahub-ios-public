import 'package:flutter_test/flutter_test.dart';
import 'package:mediahub_app/services/client_resolver.dart';
import 'package:mediahub_app/models/models.dart';

void main() {
  group('ClientResolver declarative direct resolution', () {
    test('rejects executable script fields and enforces HTTPS + allowedHosts', () {
      expect(
        DeclarativePlayRule.fromJson({
          'source': 'bad',
          'allowedHosts': ['cdn.example.com'],
          'play': {
            'urlTemplate': 'http://cdn.example.com/v/{id}',
            'extract': {'type': 'json_path', 'expr': 'data.url'},
          },
        }),
        isNull,
      );
      expect(
        DeclarativePlayRule.fromJson({
          'source': 'bad2',
          'allowedHosts': ['cdn.example.com'],
          'play': {
            'urlTemplate': 'https://evil.other.com/v/{id}',
            'extract': {'type': 'json_path', 'expr': 'data.url'},
          },
        }),
        isNull,
      );
    });

    test('extracts play URL declaratively via json_path and regex, and cools down on repeated failure', () async {
      final resolver = ClientResolver.instance;
      resolver.loadRulesFromJson({
        'rules': [
          {
            'source': 'tx',
            'enabled': true,
            'timeoutMs': 2500,
            'ttlSec': 300,
            'allowedHosts': ['api.tx.example'],
            'headers': {'Referer': 'https://api.tx.example/'},
            'play': {
              'urlTemplate': 'https://api.tx.example/play?id={id}&ep={ep}',
              'extract': {'type': 'json_path', 'expr': 'data.streams.0.m3u8'},
            },
          },
        ],
      });

      final hit = await resolver.tryResolvePlay(
        'tx',
        '42',
        ep: 3,
        httpGet: (uri, headers, timeout) async {
          expect(uri.toString(), 'https://api.tx.example/play?id=42&ep=3');
          return '{"data":{"streams":[{"m3u8":"https://edge.tx.example/42.m3u8"}]}}';
        },
      );
      expect(hit, isNotNull);
      expect(hit!.url, 'https://edge.tx.example/42.m3u8');

      // Regex extractor check
      expect(
        ClientResolver.extractFromBody('var src="https://edge.tx.example/a.m3u8";', 'regex', r'src="([^"]+)"'),
        'https://edge.tx.example/a.m3u8',
      );

      // Two consecutive failures trigger cooldown so subsequent calls fast-fallback to NAS
      await resolver.tryResolvePlay('tx', '42', httpGet: (_, __, ___) async => throw Exception('timeout'));
      await resolver.tryResolvePlay('tx', '42', httpGet: (_, __, ___) async => throw Exception('timeout'));
      expect(resolver.isCoolingDown('tx'), isTrue);
      final skipped = await resolver.tryResolvePlay('tx', '42', httpGet: (_, __, ___) async => '{"data":{"streams":[{"m3u8":"https://x/1.m3u8"}]}}');
      expect(skipped, isNull);
    });

    test('url passthrough rule + stripPrefix (tx/hv)', () async {
      final resolver = ClientResolver.instance;
      resolver.loadRulesFromJson({
        'rules': [
          {
            'source': 'tx',
            'enabled': true,
            'allowedHosts': ['t.5gcdn.xyz'],
            'headers': {'Referer': 'https://tangxin01.xyz/'},
            'play': {
              'urlTemplate': 'https://t.5gcdn.xyz/videos/{id}/index.m3u8',
              'extract': {'type': 'url'},
            },
          },
          {
            'source': 'hv',
            'enabled': true,
            'allowedHosts': ['huang.video'],
            'play': {
              'urlTemplate': 'https://huang.video/videos/{id}',
              'stripPrefix': 'v',
              'extract': {'type': 'regex', 'expr': r'(https://[a-z0-9.\-]*matecdn\.com/videos/[a-z0-9]+/master\.m3u8)'},
            },
          },
        ],
      });
      expect(resolver.supports('tx'), isTrue);
      resolver.recordSuccess('tx');
      resolver.recordSuccess('hv');
      expect(resolver.supports('hv'), isTrue);
      expect(resolver.supports('hg'), isFalse);
      final tx = await resolver.tryResolvePlay('tx', '36378',
          httpGet: (uri, headers, timeout) async {
        expect(uri.toString(), 'https://t.5gcdn.xyz/videos/36378/index.m3u8');
        expect(headers['Referer'], 'https://tangxin01.xyz/');
        return '#EXTM3U\nseg0.ts\n';
      });
      expect(tx?.url, 'https://t.5gcdn.xyz/videos/36378/index.m3u8');
      final hv = await resolver.tryResolvePlay('hv', 'v6864',
          httpGet: (uri, headers, timeout) async {
        expect(uri.toString(), 'https://huang.video/videos/6864');
        return '<script>"https://h.matecdn.com/videos/a7bffd72/master.m3u8"</script>';
      });
      expect(hv?.url, 'https://h.matecdn.com/videos/a7bffd72/master.m3u8');
    });

    test('MediaItem VIP 标由服务端下发 vip 字段驱动', () {
      final a = MediaItem.fromJson({'id': 'x', 'title': 't', 'src': 'mhxs', 'desc': '图包 3P + 23v', 'vip': true});
      expect(a.badges.contains('VIP'), isTrue);
      final b = MediaItem.fromJson({'id': 'x', 'title': 't', 'src': 'mhxs', 'desc': '图包 397P'});
      expect(b.badges.contains('VIP'), isFalse);
      final c = MediaItem.fromJson({'id': 'x', 'title': 't', 'src': 'dy', 'locked': 'vip'});
      expect(c.badges.contains('VIP'), isTrue);
    });
  });
}
