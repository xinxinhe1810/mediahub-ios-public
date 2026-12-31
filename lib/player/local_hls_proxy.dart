import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

/// App 内本地 HLS 代理：
/// - 播放器只访问 127.0.0.1，由代理带 Referer/UA 向上游（NAS 代理或源站 CDN）取流
/// - 重写 m3u8 里的分片/密钥/master 子清单 URI 到本地代理
/// - 初次播放预热到的分片会写入同一份缓存，重复播放/拖动更快
/// - 分片流式转发（小分片 tee 进缓存）；单例 HttpClient 复用连接；LRU 缓存与增量磁盘索引
/// - 只做透传和改写，不碰源站密钥/凭据；失败时上层自动回退原地址
class LocalHlsProxy {
  LocalHlsProxy._();
  static final LocalHlsProxy instance = LocalHlsProxy._();

  HttpServer? _server;
  Future<void>? _starting;
  final Map<String, Map<String, String>> _headers = {};
  final Map<String, List<int>> _segCache = {};
  final Map<String, String> _segType = {};
  final Map<String, int> _segTouch = {};
  final Map<String, List<String>> _nextUpstreams = {};
  int _touchSeq = 0;
  int _cacheBytes = 0;
  int _hits = 0;
  int _misses = 0;
  int _diskHits = 0;
  int _diskWrites = 0;
  int _activeFetches = 0;
  int _prefetchActive = 0;
  final List<Completer<void>> _waiters = [];
  final Set<String> _prefetching = {};

  static int maxConcurrentFetches = 8;
  static int maxPrefetchConcurrent = 2;
  static const int cacheableSegmentBytes = 3 * 1024 * 1024;
  static const int defaultMaxHeight = 1080;
  static String? cacheDirOverride;
  Directory? _diskDir;
  bool _diskChecked = false;
  final Map<String, int> _diskIndex = {};
  int _diskTotal = 0;
  bool _diskIndexed = false;
  HttpClient _client = _newClient();
  String _token = '';
  static const _maxCacheBytes = 80 * 1024 * 1024;
  static const _maxDiskBytes = 200 * 1024 * 1024;

  static HttpClient _newClient() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 5)
    ..idleTimeout = const Duration(seconds: 15)
    ..maxConnectionsPerHost = 8
    ..autoUncompress = false;

  bool get running => _server != null;
  int get hits => _hits;
  int get misses => _misses;
  int get cacheBytes => _cacheBytes;
  int get diskHits => _diskHits;
  int get diskWrites => _diskWrites;
  int get activeFetches => _activeFetches;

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

  /// 启动后在后台预建本地 HTTP 服务与磁盘索引，避免首次播放才 bind。
  Future<void> prestart() async {
    try {
      await _ensureStarted();
      await _ensureDiskIndex();
    } catch (_) {}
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
    _segTouch[upstream] = ++_touchSeq;
    _cacheBytes += bytes.length;
    while (_cacheBytes > _maxCacheBytes && _segCache.isNotEmpty) {
      // LRU：淘汰最久未访问的条目
      var oldest = _segCache.keys.first;
      var oldestTouch = _segTouch[oldest] ?? 0;
      for (final k in _segCache.keys) {
        final t = _segTouch[k] ?? 0;
        if (t < oldestTouch) {
          oldest = k;
          oldestTouch = t;
        }
      }
      final old = _segCache.remove(oldest)!;
      _segType.remove(oldest);
      _segTouch.remove(oldest);
      _cacheBytes -= old.length;
      if (oldest == upstream) break;
    }
  }

  bool _memoryHit(String upstream) {
    if (!_segCache.containsKey(upstream)) return false;
    _segTouch[upstream] = ++_touchSeq;
    return true;
  }

  /// 把播放器的 m3u8 地址包一层本地代理；非 m3u8 或启动失败返回原地址。
  /// 不做验证性 GET；错误交给播放器错误回调，上层自动回退原地址。
  Future<String> wrap(String url, Map<String, String> headers) async {
    if (!isHls(url)) return url;
    try {
      await _ensureStarted();
      return _wrap(url, headers);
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
      String base;
      if (cacheDirOverride != null) {
        base = cacheDirOverride!;
      } else {
        try {
          // iOS: Library/Caches；Android: cacheDir；不被系统当作临时文件随时清掉
          final d = await getApplicationCacheDirectory();
          base = '${d.path}/hls';
        } catch (_) {
          base = '${Directory.systemTemp.path}/mh_hls_cache';
        }
      }
      final d = Directory(base);
      if (!await d.exists()) await d.create(recursive: true);
      _diskDir = d;
    } catch (_) {
      _diskDir = null;
    }
    return _diskDir;
  }

  Future<void> _ensureDiskIndex() async {
    if (_diskIndexed) return;
    _diskIndexed = true;
    final d = await _disk();
    if (d == null) return;
    try {
      await for (final e in d.list(followLinks: false)) {
        if (e is File && e.path.endsWith('.seg')) {
          try {
            final st = await e.stat();
            _diskIndex[e.path] = st.size;
            _diskTotal += st.size;
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  File _segFile(Directory d, String upstream) => File('${d.path}/${_hashName(upstream)}.seg');

  Future<List<int>?> _diskRead(String upstream) async {
    final d = await _disk();
    if (d == null) return null;
    try {
      final f = _segFile(d, upstream);
      if (!await f.exists()) return null;
      return await f.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  Future<bool> _diskHas(String upstream) async {
    final d = await _disk();
    if (d == null) return false;
    try {
      return await _segFile(d, upstream).exists();
    } catch (_) {
      return false;
    }
  }

  Future<void> _diskWrite(String upstream, List<int> bytes) async {
    final d = await _disk();
    if (d == null) return;
    try {
      await _ensureDiskIndex();
      final f = _segFile(d, upstream);
      final tmp = File('${f.path}.part');
      await tmp.writeAsBytes(bytes, flush: false);
      await tmp.rename(f.path);
      _diskWrites++;
      final old = _diskIndex[f.path];
      if (old != null) _diskTotal -= old;
      _diskIndex[f.path] = bytes.length;
      _diskTotal += bytes.length;
      if (_diskTotal > _maxDiskBytes) unawaited(_pruneDisk());
    } catch (_) {}
  }

  Future<void> _pruneDisk() async {
    try {
      await _ensureDiskIndex();
      if (_diskTotal <= _maxDiskBytes) return;
      final mtimes = <String, DateTime>{};
      final sizes = <String, int>{};
      for (final p in _diskIndex.keys.toList()) {
        try {
          final st = await File(p).stat();
          mtimes[p] = st.modified;
          sizes[p] = st.size;
        } catch (_) {
          _diskIndex.remove(p);
        }
      }
      final paths = sizes.keys.toList()
        ..sort((a, b) => (mtimes[a] ?? DateTime(2000)).compareTo(mtimes[b] ?? DateTime(2000)));
      for (final p in paths) {
        if (_diskTotal <= _maxDiskBytes * 0.8) break;
        try {
          await File(p).delete();
          _diskTotal -= sizes[p] ?? 0;
          _diskIndex.remove(p);
        } catch (_) {}
      }
      if (_diskTotal < 0) _diskTotal = 0;
    } catch (_) {}
  }

  Future<bool> _acquire(Duration timeout) async {
    if (_activeFetches < maxConcurrentFetches) {
      _activeFetches++;
      return true;
    }
    final c = Completer<void>();
    _waiters.add(c);
    try {
      await c.future.timeout(timeout);
      return true;
    } catch (_) {
      _waiters.remove(c);
      return false;
    }
  }

  void _release() {
    if (_waiters.isNotEmpty) {
      final c = _waiters.removeAt(0);
      if (!c.isCompleted) {
        c.complete();
        return;
      }
    }
    if (_activeFetches > 0) _activeFetches--;
  }

  Future<HttpClientResponse> _openUpstream(String url, Map<String, String> headers, {String? range}) async {
    final upReq = await _client.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 6));
    headers.forEach((name, value) {
      try {
        upReq.headers.set(name, value);
      } catch (_) {}
    });
    if (range != null) upReq.headers.set(HttpHeaders.rangeHeader, range);
    return upReq.close().timeout(const Duration(seconds: 8));
  }

  Future<List<int>> _readAll(HttpClientResponse resp, {int maxBytes = 4 * 1024 * 1024}) async {
    final b = BytesBuilder(copy: false);
    await for (final chunk in resp.timeout(const Duration(seconds: 25))) {
      if (b.length + chunk.length > maxBytes) {
        b.add(chunk.sublist(0, maxBytes - b.length));
        break;
      }
      b.add(chunk);
    }
    return b.takeBytes();
  }

  /// 把上游分片读入缓存（预热/预取共用）。返回是否成功写入。
  Future<bool> _fetchAndCache(String upstream, Map<String, String> headers) async {
    final ok = await _acquire(const Duration(seconds: 8));
    if (!ok) return false;
    try {
      final upResp = await _openUpstream(upstream, headers);
      if (upResp.statusCode < 200 || upResp.statusCode >= 300) {
        await upResp.drain<void>();
        return false;
      }
      final ct = upResp.headers.contentType?.mimeType ?? 'application/octet-stream';
      final len = upResp.contentLength;
      if (len > cacheableSegmentBytes) {
        await upResp.drain<void>();
        return false;
      }
      final bytes = await _readAll(upResp, maxBytes: len >= 0 && len < 1024 ? 1024 * 1024 : cacheableSegmentBytes);
      if (bytes.isEmpty) return false;
      _putMemory(upstream, bytes, ct);
      await _diskWrite(upstream, bytes);
      return true;
    } catch (_) {
      return false;
    } finally {
      _release();
    }
  }

  /// 播放前探测（v4.2）：后端已补齐 /api/ls/play、/api/av/stream、/api/gal/vstream 的 HEAD，
  /// 统一用 HEAD 探测可达性与文件长度/类型，绝不再用 GET 拉正文。
  Future<int?> headProbe(String url, Map<String, String> headers, {Duration timeout = const Duration(seconds: 3)}) async {
    try {
      final req = await _client.openUrl('HEAD', Uri.parse(url)).timeout(timeout);
      headers.forEach((k, v) {
        try { req.headers.set(k, v); } catch (_) {}
      });
      final resp = await req.close().timeout(timeout);
      await resp.drain<void>();
      return resp.statusCode;
    } catch (_) {
      return null;
    }
  }

  /// 只有 NAS 本地直出流（后端已实现 do_HEAD）才做 HEAD 探测；HLS/在线源仍由播放器自行请求。
  static bool isHeadProbeCandidate(String url) {
    final low = url.toLowerCase();
    return low.contains('/api/ls/play') || low.contains('/api/av/stream') || low.contains('/api/gal/vstream');
  }

  /// 预热：与播放共用同一份代理缓存。m3u8 会按码率挑选子清单并写入前两片/密钥。
  Future<void> warm(String url, Map<String, String> headers, {int maxHeight = defaultMaxHeight}) async {
    try {
      if (!isHls(url)) {
        // 直链：只做 HEAD 探测（暖 DNS/TLS、确认可达），不再发 GET 拉 64KB
        await headProbe(url, headers, timeout: const Duration(seconds: 5));
        return;
      }
      await _warmPlaylist(url, headers, maxHeight, 0);
    } catch (_) {
      // 预热失败不影响正常播放
    }
  }

  Future<void> _warmPlaylist(String url, Map<String, String> headers, int maxHeight, int depth) async {
    if (depth > 1) return;
    final ok = await _acquire(const Duration(seconds: 6));
    if (!ok) return;
    List<int> body;
    try {
      final resp = await _openUpstream(url, headers);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        await resp.drain<void>();
        return;
      }
      body = await _readAll(resp, maxBytes: 2 * 1024 * 1024);
    } finally {
      _release();
    }
    final text = utf8.decode(body, allowMalformed: true);
    final base = Uri.parse(url);
    if (text.contains('#EXT-X-STREAM-INF')) {
      final variant = _pickVariant(text, base, maxHeight);
      if (variant != null && variant.isNotEmpty) {
        await _warmPlaylist(variant, headers, maxHeight, depth + 1);
      }
      return;
    }
    final segs = <String>[];
    String? keyUrl;
    for (final raw in text.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXT-X-KEY')) {
        final m = RegExp(r'URI="([^"]+)"').firstMatch(line);
        if (m != null) keyUrl ??= base.resolve(m.group(1)!).toString();
        continue;
      }
      if (line.startsWith('#')) continue;
      segs.add(base.resolve(line).toString());
      if (segs.length >= 2) break;
    }
    for (var i = 0; i < segs.length; i++) {
      final next = segs.sublist(i + 1, min(segs.length, i + 3));
      if (next.isNotEmpty) _nextUpstreams[segs[i]] = next;
    }
    if (keyUrl != null) {
      try {
        await _fetchAndCache(keyUrl, headers);
      } catch (_) {}
    }
    for (final s in segs) {
      final okSeg = await _fetchAndCache(s, headers);
      if (!okSeg) break;
    }
  }

  /// master playlist 按 BANDWIDTH/RESOLUTION 选择：优先不超过 maxHeight 的最高码率，
  /// 没有低于上限的 RESOLUTION 时取最接近的，最后退化到最大 BANDWIDTH。
  static String? _pickVariant(String text, Uri base, int maxHeight) {
    final variants = <_Variant>[];
    final lines = text.split('\n');
    var pending = false;
    var bw = 0;
    var h = 0;
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXT-X-STREAM-INF')) {
        pending = true;
        bw = int.tryParse(RegExp(r'BANDWIDTH=(\d+)').firstMatch(line)?.group(1) ?? '') ?? 0;
        final res = RegExp(r'RESOLUTION=\d+x(\d+)').firstMatch(line)?.group(1);
        h = int.tryParse(res ?? '') ?? 0;
        continue;
      }
      if (line.startsWith('#')) continue;
      if (pending) {
        variants.add(_Variant(base.resolve(line).toString(), bw, h));
        pending = false;
      }
    }
    if (variants.isEmpty) return null;
    final capped = variants.where((v) => v.height > 0 && v.height <= maxHeight).toList();
    if (capped.isNotEmpty) {
      capped.sort((a, b) => a.bandwidth.compareTo(b.bandwidth));
      return capped.last.url;
    }
    final withRes = variants.where((v) => v.height > 0).toList();
    if (withRes.isNotEmpty) {
      withRes.sort((a, b) => a.height.compareTo(b.height));
      return withRes.first.url;
    }
    variants.sort((a, b) => a.bandwidth.compareTo(b.bandwidth));
    return variants.last.url;
  }

  void _schedulePrefetch(String upstream) {
    final next = _nextUpstreams[upstream];
    if (next == null || next.isEmpty) return;
    if (_prefetchActive >= maxPrefetchConcurrent) return;
    if (_activeFetches >= maxConcurrentFetches - 1) return;
    for (final u in next) {
      if (_segCache.containsKey(u) || _prefetching.contains(u)) continue;
      _prefetching.add(u);
      _prefetchActive++;
      unawaited(() async {
        try {
          final headers = _headersOfUrl(u);
          if (headers != null && !await _hasCached(u)) {
            await _fetchAndCache(u, headers);
          }
        } catch (_) {
        } finally {
          _prefetchActive--;
          _prefetching.remove(u);
        }
      }());
      break; // 每次只预取下一片，控制带宽
    }
  }

  Future<bool> _hasCached(String upstream) async {
    if (_segCache.containsKey(upstream)) return true;
    return _diskHas(upstream);
  }

  Map<String, String>? _headersOfUrl(String url) => _headers[_key(url)];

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
      final range = req.headers.value(HttpHeaders.rangeHeader);
      final isFullGet = (req.method == 'GET' && range == null);

      // 1) 内存缓存（支持 Range 切片）
      if (req.method == 'GET' && _memoryHit(upstream)) {
        _hits++;
        final data = _segCache[upstream]!;
        await _serveCached(req, data, _segType[upstream] ?? 'application/octet-stream', range);
        return;
      }
      // 2) 磁盘缓存
      if (req.method == 'GET') {
        if (await _diskHas(upstream)) {
          final disk = await _diskRead(upstream);
          if (disk != null && disk.isNotEmpty) {
            _diskHits++;
            _hits++;
            _putMemory(upstream, disk, 'application/octet-stream');
            await _serveCached(req, disk, 'application/octet-stream', range);
            return;
          }
        }
      }

      final ok = await _acquire(const Duration(seconds: 15));
      if (!ok) {
        req.response.statusCode = HttpStatus.serviceUnavailable;
        await req.response.close();
        return;
      }
      try {
        final upResp = await _openUpstream(upstream, headers, range: range);
        final ct = upResp.headers.contentType?.mimeType ?? 'application/octet-stream';
        final isPlaylist = ct.contains('mpegurl') || _looksLikePlaylist(upstream);

        req.response.statusCode = upResp.statusCode;
        if (isPlaylist) {
          final bytes = await _readAll(upResp, maxBytes: 4 * 1024 * 1024);
          var out = bytes;
          if (upResp.statusCode >= 200 && upResp.statusCode < 300) {
            final text = utf8.decode(bytes, allowMalformed: true);
            out = utf8.encode(_rewritePlaylist(text, Uri.parse(upstream), headers));
            req.response.headers.set(HttpHeaders.contentTypeHeader, 'application/vnd.apple.mpegurl');
          } else {
            req.response.headers.set(HttpHeaders.contentTypeHeader, ct);
          }
          req.response.headers.set(HttpHeaders.contentLengthHeader, out.length.toString());
          req.response.add(out);
          await req.response.close();
          return;
        }

        // 非播放列表：流式转发；小分片 tee 进缓存
        final contentLength = upResp.contentLength;
        final cacheable = isFullGet &&
            upResp.statusCode == 200 &&
            (contentLength < 0 || contentLength <= cacheableSegmentBytes);
        final cacheBuilder = cacheable ? BytesBuilder(copy: false) : null;
        if (cacheable) _misses++;
        req.response.headers.set(HttpHeaders.contentTypeHeader, ct);
        final rangeHeader = upResp.headers.value(HttpHeaders.contentRangeHeader);
        if (rangeHeader != null) {
          req.response.headers.set(HttpHeaders.contentRangeHeader, rangeHeader);
        }
        if (contentLength >= 0) {
          req.response.headers.set(HttpHeaders.contentLengthHeader, contentLength.toString());
        } else {
          req.response.bufferOutput = false;
        }
        var pendingFlush = 0;
        var aborted = false;
        try {
          await for (final chunk in upResp.timeout(const Duration(seconds: 25))) {
            if (cacheBuilder != null && cacheBuilder.length + chunk.length <= cacheableSegmentBytes) {
              cacheBuilder.add(chunk);
            }
            req.response.add(chunk);
            pendingFlush += chunk.length;
            if (pendingFlush >= 64 * 1024) {
              await req.response.flush();
              pendingFlush = 0;
            }
          }
        } catch (_) {
          aborted = true;
        }
        if (!aborted && cacheBuilder != null && cacheBuilder.isNotEmpty) {
          final bytes = cacheBuilder.takeBytes();
          final mime = ct.isEmpty ? 'application/octet-stream' : ct;
          _putMemory(upstream, bytes, mime);
          await _diskWrite(upstream, bytes);
          _schedulePrefetch(upstream);
        }
        try {
          await req.response.close();
        } catch (_) {}
      } finally {
        _release();
      }
    } catch (_) {
      // 上游失败时尝试离线磁盘缓存
      if (req.method == 'GET') {
        try {
          final parts = req.uri.path.split('/');
          final k = parts.length == 4 ? parts[3] : '';
          final up = (parts.length == 4 && parts[2] == _token) ? utf8.decode(base64Url.decode(k)) : '';
          final disk = up.isEmpty ? null : await _diskRead(up);
          if (disk != null && disk.isNotEmpty) {
            _diskHits++;
            await _serveCached(req, disk, 'application/octet-stream', req.headers.value(HttpHeaders.rangeHeader));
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

  static bool _looksLikePlaylist(String url) {
    final p = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    return p.endsWith('.m3u8') || p.endsWith('.m3u');
  }

  Future<void> _serveCached(HttpRequest req, List<int> data, String ct, String? range) async {
    req.response.headers.set(HttpHeaders.contentTypeHeader, ct);
    req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    if (range != null) {
      final m = RegExp(r'bytes=(\d*)-(\d*)').firstMatch(range);
      if (m != null) {
        final sRaw = m.group(1) ?? '';
        final eRaw = m.group(2) ?? '';
        var start = int.tryParse(sRaw) ?? 0;
        var end = int.tryParse(eRaw) ?? (data.length - 1);
        if (sRaw.isEmpty) {
          final suffix = int.tryParse(eRaw) ?? 0;
          start = max(0, data.length - suffix);
          end = data.length - 1;
        }
        if (start < 0) start = 0;
        if (end >= data.length) end = data.length - 1;
        if (start > end) {
          req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          await req.response.close();
          return;
        }
        final slice = data.sublist(start, end + 1);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/${data.length}');
        req.response.headers.set(HttpHeaders.contentLengthHeader, slice.length.toString());
        req.response.add(slice);
        await req.response.close();
        return;
      }
    }
    req.response.headers.set(HttpHeaders.contentLengthHeader, data.length.toString());
    req.response.add(data);
    await req.response.close();
  }

  String _rewritePlaylist(String text, Uri base, Map<String, String> headers) {
    final out = <String>[];
    final segUrls = <String>[];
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
      segUrls.add(abs);
      out.add(_wrap(abs, headers));
    }
    for (var i = 0; i < segUrls.length; i++) {
      final next = segUrls.sublist(i + 1, min(segUrls.length, i + 3));
      if (next.isNotEmpty) _nextUpstreams[segUrls[i]] = next;
    }
    return out.join('\n');
  }

  Future<void> close() async {
    await _server?.close(force: true);
    _server = null;
    _segCache.clear();
    _segType.clear();
    _segTouch.clear();
    _headers.clear();
    _nextUpstreams.clear();
    _prefetching.clear();
    _waiters.clear();
    _activeFetches = 0;
    _prefetchActive = 0;
    _cacheBytes = 0;
    _diskChecked = false;
    _diskDir = null;
    _diskIndexed = false;
    _diskIndex.clear();
    _diskTotal = 0;
    try {
      _client.close(force: true);
    } catch (_) {}
    _client = _newClient();
  }
}

class _Variant {
  final String url;
  final int bandwidth;
  final int height;
  const _Variant(this.url, this.bandwidth, this.height);
}
