import 'package:flutter_test/flutter_test.dart';
import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/player/secure_webview_image_decoder.dart';
import 'package:mediahub_app/services/route_ranker.dart';

void main() {
  group('MKV container routing & dynamic 4-tier route ranker', () {
    test('routes MKV/AVI/FLV directly to libmpv instead of hitting AVPlayer timeout', () {
      expect(MhVideoController.isMkvOrUnsupportedContainer('http://192.168.5.33:8890/files/MIDV-403.mkv'), isTrue);
      expect(MhVideoController.isMkvOrUnsupportedContainer('http://192.168.5.33:8890/api/av/stream?id=403&ext=mkv'), isTrue);
      expect(MhVideoController.isMkvOrUnsupportedContainer('http://192.168.5.33:8890/files/demo.mp4'), isFalse);
      expect(MhVideoController.isMkvOrUnsupportedContainer('https://cdn.example/index.m3u8'), isFalse);
    });

    test('detects LAN vs Tailscale vs IPv6 WAN and reorders 4 tiers dynamically', () {
      expect(RouteRanker.detectScope('http://192.168.5.33:8890'), NetworkScope.lan);
      expect(RouteRanker.detectScope('http://100.82.12.5:8890'), NetworkScope.tailscale);
      expect(RouteRanker.detectScope('https://nas.my.ts.net:8890'), NetworkScope.tailscale);
      expect(RouteRanker.detectScope('http://[240e:3b4:1234::1]:8890'), NetworkScope.ipv6Wan);

      final ranker = RouteRanker.instance;
      ranker.reset();

      // LAN with cached NAS copy -> local first
      final lanOrder = ranker.rank(src: 'tx', baseUrl: 'http://192.168.5.33:8890', hasNasCache: true);
      expect(lanOrder.first, MediaLoadPath.local);

      // Tailscale / IPv6 WAN for online source -> client direct first to save NAS upload bandwidth
      final tsOrder = ranker.rank(src: 'tx', baseUrl: 'http://100.82.12.5:8890', hasNasCache: true);
      expect(tsOrder.first, MediaLoadPath.client);
      expect(tsOrder[1], MediaLoadPath.direct);

      // Repeated failure on client path automatically demotes it below direct
      ranker.noteOutcome('tx', MediaLoadPath.client, ok: false);
      ranker.noteOutcome('tx', MediaLoadPath.client, ok: false);
      final demoted = ranker.rank(src: 'tx', baseUrl: 'http://100.82.12.5:8890', hasNasCache: false);
      expect(demoted.first, MediaLoadPath.direct);

      // WAN lowers concurrent image preload to avoid saturating home upload
      expect(RouteRanker.recommendedImageConcurrency('http://100.82.12.5:8890'), 2);
      expect(RouteRanker.recommendedImageConcurrency('http://192.168.5.33:8890'), 6);
    });

    test('builds CSP + SRI locked hidden WebView HTML from dynamic rule and rejects missing SRI', () {
      expect(
        ImageDecoderRule.fromJson({
          'scriptUrl': 'https://chigua.com/img.min.js',
          'integrity': 'invalid',
          'allowedImgHosts': ['pic.ksfwni.cn'],
        }),
        isNull,
      );
      final rule = ImageDecoderRule.fromJson({
        'scriptUrl': 'https://chigua.com/img.min.js',
        'integrity': 'sha384-MVVwvIkhv910OHKv33hgpzhg4ilp03OIikqWHNaFLNohW+1gZnjCPbGaudsdaA2n',
        'allowedImgHosts': ['pic.ksfwni.cn'],
      });
      expect(rule, isNotNull);
      final html = SecureWebViewImageDecoder.buildLockedHtml(rule!);
      expect(html, contains("default-src 'none'"));
      expect(html, contains('sha384-MVVwvIkhv910OHKv33hgpzhg4ilp03OIikqWHNaFLNohW+1gZnjCPbGaudsdaA2n'));
      expect(html, contains('https://pic.ksfwni.cn'));
    });
  });
}
