import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// App 内本地 HLS 代理：
/// - 播放器只访问 127.0.0.1，由代理带 Referer/UA 向上游（NAS 代理或源站 CDN）取流
/// - 重写 m3u8 里的分片/密钥/master 子清单 URI 到本地代理
/// - 首次播放预热到的分片会被缓存，重复播放/拖动更快
/// - 只做透传和改写，不碰源站密钥/凭据；失败时上层自动回退原地址
class LocalHlsProxy {
  LocalHlsProxy._();
  static final LocalHlsProxy instance = LocalHlsProxy._();

  HttpServer? _server;
  Future<void>? _starting;
  final Map<String, Map<String, String>> _headers = {};
  final Map<String, List<int>> _segCache = {};
  final Map<String, String> _segType = {};
  int _cacheBytes = 0;
  int _hits = 0;
  int _misses = 0;
  int _diskHits = 0;
  int _diskWrites = 0;
  int _activeFetches = 0;
  static int maxConcurrentFetches = 4;
  static String? cacheDirOverride;
  Directory? _diskDir;
  bool _diskChecked = false;
  String _token = '';
  static const _maxCacheBytes = 80 * 1024 * 1024;
  static const _maxDiskBytes = 200 * 1024 * 1024;

  bool get running => _server != null;
  int get hits => _hits;
  int get misses => _misses;
  int get cacheBytes => _cacheBytes;
  int get diskHits => _diskHits;
  int get diskWrites => _diskWrites;

  static bool isHls(String url) {
    final lower = url.toLowerCase();
    return lower.contains('.m3u8') || lower.contains('/m3u8');
  }

  Future<void> _ensureStarted() async {
    if (_server != null) return;
    if (_starting != null) return _starting;
    _starting = () async {
      final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final rnd = Random.secure();
      _token = base64Url.encode(List<int>.generate(16, (_) => rnd.nextInt(256)));
      _server = s;
      s.listen(_handle, onError: (_) {});
    }().whenComplete(() => _starting = null);
    return _starting;
  }

  String _key(String url) => base64Url.encode(utf8.encode(url));

  String _wrap(String absoluteUrl, Map<String, String> headers) {
    final k = _key(absoluteUrl);
    if (_headers.length >= 16384) {
      _headers.remove(_headers.keys.first);
    }
    _headers[k] = Map<String, String>.from(headers);
    return 'http://127.0.0.1:${_server!.port}/p/$_token/$k';
  }

  void _putMemory(String upstream, List<int> bytes, String ct) {
    if (_segCache.containsKey(upstream)) _cacheBytes -= _segCache[upstream]!.length;
    _segCache.remove(upstream);
    _segCache[upstream] = bytes;
    _segType[upstream] = ct;
    _cacheBytes += bytes.length;
    while (_cacheBytes > _maxCacheBytes && _segCache.isNotEmpty) {
      final oldest = _segCache.keys.first;
      final old = _segCache.remove(oldest)!;
      _segType.remove(oldest);
      _cacheBytes -= old.length;
      if (oldest == upstream) break;
    }
  }

  /// 把播放器的 m3u8 地址包一层本地代理；非 m3u8 或启动失败返回原地址。
  Future<String> wrap(String url, Map<String, String> headers) async {
    if (!isHls(url)) return url;
    try {
      await _ensureStarted();
      final wrapped = _wrap(url, headers);
      // 先拉一次 playlist 验证可用（也顺便让代理缓存分片）
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
      try {
        final req = await client.getUrl(Uri.parse(wrapped)).timeout(const Duration(seconds: 5));
        final resp = await req.close().timeout(const Duration(seconds: 6));
        await resp.drain<void>().timeout(const Duration(seconds: 6));
        if (resp.statusCode < 200 || resp.statusCode >= 300) return url;
      } finally {
        client.close(force: true);
      }
      return wrapped;
    } catch (_) {
      return url;
    }
  }

  static String _hashName(String url) {
    // FNV-1a 64-bit：URL 很长时也生成稳定短文件名
    var h = 0xcbf29ce484222325;
    for (final c in utf8.encode(url)) {
      h ^= c;
      h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    return h.toRadixString(16).padLeft(16, '0');
  }

  Future<Directory?> _disk() async {
    if (_diskChecked) return _diskDir;
    _diskChecked = true;
    try {
      final d = Directory(cacheDirOverride ?? '${Directory.systemTemp.path}/mh_hls_cache');
      if (!await d.exists()) await d.create(recursive: true);
      _diskDir = d;
    } catch (_) {
      _diskDir = null;
    }
    return _diskDir;
  }

  Future<List<int>?> _diskRead(String upstream) async {
    final d = await _disk();
    if (d == null) return null;
    try {
      final f = File('${d.path}/${_hashName(upstream)}.seg');
      if (!await f.exists()) return null;
      return await f.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  Future<void> _diskWrite(String upstream, List<int> bytes) async {
    final d = await _disk();
    if (d == null) return;
    try {
      final f = File('${d.path}/${_hashName(upstream)}.seg');
      final tmp = File('${f.path}.part');
      await tmp.writeAsBytes(bytes, flush: false);
      await tmp.rename(f.path);
      _diskWrites++;
      await _pruneDisk(d);
    } catch (_) {}
  }

  Future<void> _pruneDisk(Directory d) async {
    try {
      final fs = <FileStat>[];
      final files = <File>[];
      await for (final e in d.list(followLinks: false)) {
        if (e is File && e.path.endsWith('.seg')) {
          final st = await e.stat();
          fs.add(st);
          files.add(e);
        }
      }
      var total = 0;
      for (final st in fs) total += st.size;
      if (total <= _maxDiskBytes) return;
      final idx = List<int>.generate(files.length, (i) => i)
        ..sort((a, b) => fs[a].modified.compareTo(fs[b].modified));
      for (final i in idx) {
        if (total <= _maxDiskBytes * 0.8) break;
        try {
          await files[i].delete();
          total -= fs[i].size;
        } catch (_) {}
      }
    } catch (_) {}
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      final path = req.uri.path;
      final seg = path.split('/');
      // /p/<session token>/<key>
      if (seg.length != 4 || seg[1] != 'p' || seg[2] != _token || _token.isEmpty) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final k = seg[3];
      String upstream;
      try {
        upstream = utf8.decode(base64Url.decode(k));
      } catch (_) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final headers = _headers[k] ?? const <String, String>{};
      var acquired = false;
      final range = req.headers.value(HttpHeaders.rangeHeader);
      final isFullGet = (req.method == 'GET' && range == null);

      if (isFullGet && _segCache.containsKey(upstream)) {
        _hits++;
        final data = _segCache[upstream]!;
        req.response.headers.set(HttpHeaders.contentTypeHeader, _segType[upstream] ?? 'application/octet-stream');
        req.response.headers.set(HttpHeaders.contentLengthHeader, data.length.toString());
        req.response.add(data);
        await req.response.close();
        return;
      }
      if (isFullGet) {
        final disk = await _diskRead(upstream);
        if (disk != null && disk.isNotEmpty) {
          _diskHits++;
          _hits++;
          _putMemory(upstream, disk, 'application/octet-stream');
          req.response.headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream');
          req.response.headers.set(HttpHeaders.contentLengthHeader, disk.length.toString());
          req.response.add(disk);
          await req.response.close();
          return;
        }
      }
      final waitUntil = DateTime.now().add(const Duration(seconds: 15));
      while (_activeFetches >= maxConcurrentFetches) {
        if (DateTime.now().isAfter(waitUntil)) {
          req.response.statusCode = HttpStatus.serviceUnavailable;
          await req.response.close();
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
      _activeFetches++;
      acquired = true;
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
      try {
        final upReq = await client.getUrl(Uri.parse(upstream)).timeout(const Duration(seconds: 6));
        headers.forEach((name, value) => upReq.headers.set(name, value));
        if (range != null) upReq.headers.set(HttpHeaders.rangeHeader, range);
        final upResp = await upReq.close().timeout(const Duration(seconds: 8));
        final bytes = await upResp.fold<List<int>>(<int>[], (a, b) => a..addAll(b)).timeout(const Duration(seconds: 25));
        final ct = upResp.headers.contentType?.mimeType ?? 'application/octet-stream';
        var out = bytes;

        final isPlaylist = ct.contains('mpegurl') ||
            (bytes.length >= 7 && utf8.decode(bytes.take(7).toList(), allowMalformed: true).startsWith('#EXTM3U'));
        if (isPlaylist && upResp.statusCode >= 200 && upResp.statusCode < 300) {
          final text = utf8.decode(bytes, allowMalformed: true);
          out = utf8.encode(_rewritePlaylist(text, Uri.parse(upstream), headers));
          req.response.headers.set(HttpHeaders.contentTypeHeader, 'application/vnd.apple.mpegurl');
        } else {
          req.response.headers.set(HttpHeaders.contentTypeHeader, ct);
          if (isFullGet && upResp.statusCode == 200) {
            _misses++;
            if (bytes.isNotEmpty) await _diskWrite(upstream, bytes);
            _putMemory(upstream, bytes, ct);
            while (_cacheBytes > _maxCacheBytes && _segCache.isNotEmpty) {
              final oldest = _segCache.keys.first;
              final old = _segCache.remove(oldest)!;
              _segType.remove(oldest);
              _cacheBytes -= old.length;
            }
          }
        }
        req.response.statusCode = upResp.statusCode;
        if (upResp.headers.value(HttpHeaders.contentRangeHeader) != null) {
          req.response.headers.set(HttpHeaders.contentRangeHeader, upResp.headers.value(HttpHeaders.contentRangeHeader)!);
        }
        req.response.headers.set(HttpHeaders.contentLengthHeader, out.length.toString());
        req.response.add(out);
        await req.response.close();
      } finally {
        client.close(force: true);
        if (acquired && _activeFetches > 0) _activeFetches--;
      }
    } catch (_) {
      // 上游失败时尝试离线磁盘缓存
      if (req.method == 'GET') {
        try {
          final parts = req.uri.path.split('/');
          final k = parts.length == 4 ? parts[3] : '';
          final up = (parts.length == 4 && parts[2] == _token && true) ? utf8.decode(base64Url.decode(k)) : '';
          final disk = up.isEmpty ? null : await _diskRead(up);
          if (disk != null && disk.isNotEmpty) {
            _diskHits++;
            req.response.headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream');
            req.response.headers.set(HttpHeaders.contentLengthHeader, disk.length.toString());
            req.response.add(disk);
            await req.response.close();
            return;
          }
        } catch (_) {}
      }
      try {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
      } catch (_) {}
    }
  }

  String _rewritePlaylist(String text, Uri base, Map<String, String> headers) {
    final out = <String>[];
    for (final raw in text.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) {
        out.add(raw);
        continue;
      }
      if (line.startsWith('#')) {
        if (line.contains('URI="')) {
          final rewritten = line.replaceAllMapped(RegExp(r'URI="([^"]+)"'), (m) {
            final uri = m.group(1)!;
            if (uri.startsWith('data:') || uri.startsWith('skd:')) return m.group(0)!;
            final abs = base.resolve(uri).toString();
            return 'URI="${_wrap(abs, headers)}"';
          });
          out.add(rewritten);
        } else {
          out.add(raw);
        }
        continue;
      }
      final abs = base.resolve(line).toString();
      out.add(_wrap(abs, headers));
    }
    return out.join('\n');
  }

  Future<void> close() async {
    await _server?.close(force: true);
    _server = null;
    _segCache.clear();
    _segType.clear();
    _headers.clear();
    _cacheBytes = 0;
    _diskChecked = false;
    _diskDir = null;
  }
}
