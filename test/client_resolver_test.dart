import 'package:flutter_test/flutter_test.dart';
import 'package:mediahub_app/services/client_resolver.dart';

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
  });
}
