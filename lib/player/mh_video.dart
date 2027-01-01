import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:video_player/video_player.dart' as vp;

import 'local_hls_proxy.dart';

/// 媒体播放值（兼容原 video_player 的 value 读取方式）。
class MhVideoValue {
  bool isInitialized = false;
  bool hasError = false;
  bool isPlaying = false;
  bool completed = false;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  Size size = Size.zero;

  double get aspectRatio => size.height > 0 ? size.width / size.height : 0;
}

/// 音轨信息（mkv 多音轨场景）。
class MhAudioTrack {
  final String id;
  final String? title;
  final String? language;
  const MhAudioTrack(this.id, this.title, this.language);

  String get label {
    final t = (title ?? '').trim();
    if (t.isNotEmpty) return t;
    final l = (language ?? '').trim();
    if (l.isNotEmpty) return l.toUpperCase();
    return '音轨 $id';
  }
}

/// 播放器统一封装：按 URL 路由内核。
/// - HLS(.m3u8 / NAS m3u8 接口) 与 .mp4/.mov 默认 AVPlayer（系统 HLS 栈 + 硬解），失败才回落 media_kit
/// - 其他（插件源 / 加密流）默认 media_kit，失败回落 AVPlayer
/// - 解码偏好 decodePref：auto 智能路由 / hw 强制 AVPlayer 硬解 / sw 强制 libmpv 软解；
///   首选内核失败会自动降级另一路（degraded=true），两路都失败才抛错。
/// - ready 超时 5s（AVPlayer 8s）；LocalHlsProxy.wrap 不再做验证 GET
class MhVideoController {
  String url;
  Map<String, String> headers;
  String fallbackUrl;
  final MhVideoValue value = MhVideoValue();
  final List<VoidCallback> _listeners = [];
  final List<StreamSubscription> _subs = [];

  Player? _player;
  VideoController? _vc;
  vp.VideoPlayerController? _fallback;
  Completer<void>? _mkReady;
  bool _disposed = false;
  bool _muted = true;
  double _volume = 1.0;
  bool _avFirst = false;
  bool _degraded = false;
  String _decodePref;
  String _kernel = '';
  int lastInitMs = 0;
  int lastOpenMs = 0;
  int lastReadyMs = 0;

  static bool _mediaKitInitialized = false;

  static void _ensureMediaKit() {
    if (_mediaKitInitialized) return;
    MediaKit.ensureInitialized();
    _mediaKitInitialized = true;
  }

  bool get muted => _muted;
  bool get usingFallback => _kernel == 'mpv' && _fallback != null;
  String get kernel => _kernel;
  String get decodePref => _decodePref;

  /// 首选内核失败、已自动降级到另一路时为 true（供 UI toast 提示）。
  bool get degraded => _degraded;

  MhVideoController._(this.url, this.headers, this.fallbackUrl, [this._decodePref = 'auto']) {
    _avFirst = prefersAvPlayerFor(url, _decodePref);
  }

  /// 容器/路径智能路由内核（v4.2）：
  /// - .mkv/.avi/.flv/.webm/.rmvb 天生不被系统 AVPlayer 支持 -> 0 秒直走 libmpv (media_kit) 硬解直播，绝不撞 8 秒超时墙；
  /// - HLS(.m3u8) 与 .mp4/.mov/.m4v 及常见兼容本地流 -> 优先系统 AVPlayer（省电、首帧快）。
  static bool isMkvOrUnsupportedContainer(String u) {
    final uri = Uri.tryParse(u);
    final path = (uri?.path ?? u).toLowerCase();
    final low = u.toLowerCase();
    const mpvExts = ['.mkv', '.avi', '.flv', '.webm', '.rmvb', '.wmv', '.ts'];
    if (mpvExts.any((ext) => path.endsWith(ext))) {
      // HLS .m3u8 里才会出现 .ts 分片，单文件 .ts 走 mpv
      if (!LocalHlsProxy.isHls(u)) return true;
    }
    final fmt = (uri?.queryParameters['ext'] ?? uri?.queryParameters['fmt'] ?? uri?.queryParameters['container'] ?? '').toLowerCase();
    if (const {'mkv', 'matroska', 'avi', 'flv', 'webm', 'rmvb'}.contains(fmt)) return true;
    if (low.contains('.mkv?') || low.contains('format=mkv')) return true;
    return false;
  }

  /// 解码偏好 → 首选内核：hw 强制 AVPlayer（硬解），sw 强制 libmpv（软解），auto 按容器智能路由。
  static bool prefersAvPlayerFor(String u, String decodePref) {
    if (decodePref == 'hw') return true;
    if (decodePref == 'sw') return false;
    return _prefersAvPlayer(u);
  }

  static bool _prefersAvPlayer(String u) {
    if (isMkvOrUnsupportedContainer(u)) return false;
    final low = u.toLowerCase();
    final path = (Uri.tryParse(u)?.path ?? u).toLowerCase();
    if (LocalHlsProxy.isHls(u)) return true;
    if (path.endsWith('.mp4') || path.endsWith('.mov') || path.endsWith('.m4v')) return true;
    // 本地/图集/AV 兼容格式流优先走系统 AVPlayer（硬解+Range）
    const localRoutes = [
      '/api/ls/play', '/api/ls/stream', '/api/ls/localfile', '/api/s/localfile',
      '/api/av/stream', '/api/gal/vstream', '/api/98t/video', '/api/plugins/media/', '/files/',
    ];
    return localRoutes.any(low.contains);
  }

  factory MhVideoController.networkUrl(Uri uri, {Map<String, String> httpHeaders = const {}, String fallbackUrl = '', String decodePref = 'auto'}) {
    return MhVideoController._(uri.toString(), httpHeaders, fallbackUrl, decodePref);
  }

  void addListener(VoidCallback fn) => _listeners.add(fn);
  void removeListener(VoidCallback fn) => _listeners.remove(fn);

  /// 仅供测试/外部状态同步：手动广播一次值变化（真实播放由内核事件驱动）。
  void notifyForTesting() => _notify();

  void _notify() {
    if (_disposed) return;
    for (final fn in List<VoidCallback>.from(_listeners)) {
      try { fn(); } catch (_) {}
    }
  }

  void _resetValue() {
    value.isInitialized = false;
    value.hasError = false;
    value.isPlaying = false;
    value.completed = false;
    value.position = Duration.zero;
    value.duration = Duration.zero;
    value.size = Size.zero;
  }

  Future<void> initialize() async {
    final t0 = DateTime.now();
    _degraded = false;
    _avFirst = prefersAvPlayerFor(url, _decodePref);
    if (_avFirst) {
      try {
        await _initAvPlayer();
        _kernel = 'av';
      } catch (_) {
        await _releaseAv();
        _resetValue();
        await _initMediaKit();
        _kernel = 'mpv';
        _degraded = true;
      }
    } else {
      try {
        await _initMediaKit();
        _kernel = 'mpv';
      } catch (_) {
        await _teardownMediaKit();
        _resetValue();
        try {
          await _initAvPlayer();
          _kernel = 'av';
          _degraded = true;
        } catch (e) {
          value.hasError = true;
          _notify();
          rethrow;
        }
      }
    }
    lastInitMs = DateTime.now().difference(t0).inMilliseconds;
    value.isInitialized = true;
    value.hasError = false;
    _notify();
  }

  /// 复用播放器实例切到新地址（media_kit 复用 Player；AVPlayer 换源只能重建）。
  Future<void> openUrl(String newUrl, {Map<String, String> newHeaders = const {}, String newFallbackUrl = '', bool autoplay = false}) async {
    if (_disposed) return;
    url = newUrl;
    headers = newHeaders;
    fallbackUrl = newFallbackUrl;
    _degraded = false;
    _avFirst = prefersAvPlayerFor(newUrl, _decodePref);
    final t0 = DateTime.now();
    if (!_avFirst && _kernel == 'mpv' && _player != null) {
      try {
        _resetValue();
        await _openMediaKit(url, headers, reuse: true);
        _kernel = 'mpv';
        lastInitMs = DateTime.now().difference(t0).inMilliseconds;
        value.isInitialized = true;
        value.hasError = false;
        _notify();
        if (autoplay) await play();
        return;
      } catch (_) {
        await _teardownMediaKit();
        _resetValue();
        try {
          await _initAvPlayer();
          _kernel = 'av';
          _degraded = true;
          lastInitMs = DateTime.now().difference(t0).inMilliseconds;
          value.isInitialized = true;
          _notify();
          if (autoplay) await play();
          return;
        } catch (_) {
          value.hasError = true;
          _notify();
          rethrow;
        }
      }
    }
    // AVPlayer（或尚未初始化）：释放旧实例后重建
    await _releaseAv();
    await _teardownMediaKit();
    _resetValue();
    _kernel = '';
    await initialize();
    if (autoplay) await play();
  }

  Future<({String url, Map<String, String> headers})> _resolvePlayUrl(String rawUrl, Map<String, String> hdrs) async {
    if (hdrs.isEmpty) return (url: rawUrl, headers: hdrs);
    try {
      final local = await LocalHlsProxy.instance.wrap(rawUrl, hdrs).timeout(const Duration(seconds: 2));
      if (local != rawUrl) {
        return (url: local, headers: const <String, String>{});
      }
    } catch (_) {}
    return (url: rawUrl, headers: hdrs);
  }

  void _completeReady({Object? error}) {
    final r = _mkReady;
    if (r == null || r.isCompleted) return;
    if (error != null) {
      r.completeError(StateError('$error'));
    } else {
      r.complete();
    }
  }

  Future<void> _teardownMediaKit() async {
    for (final s in _subs) {
      try { await s.cancel(); } catch (_) {}
    }
    _subs.clear();
    _mkReady = null;
    try { await _player?.dispose(); } catch (_) {}
    _player = null;
    _vc = null;
  }

  Future<void> _openMediaKit(String rawUrl, Map<String, String> hdrs, {bool reuse = false, bool play = false}) async {
    _ensureMediaKit();
    if (!reuse || _player == null) {
      await _teardownMediaKit();
      final player = Player();
      _player = player;
      await player.setVolume(_muted ? 0 : 100 * _volume);
      _vc = VideoController(player);
      _subs.add(player.stream.playing.listen((v) {
        value.isPlaying = v;
        _notify();
      }));
      _subs.add(player.stream.completed.listen((v) {
        value.completed = v;
        _notify();
      }));
      _subs.add(player.stream.position.listen((v) {
        value.position = v;
        _notify();
      }));
      _subs.add(player.stream.duration.listen((v) {
        value.duration = v;
        if (v > Duration.zero) _completeReady();
        _notify();
      }));
      _subs.add(player.stream.width.listen((v) {
        if (v != null && v > 0) {
          value.size = Size(v.toDouble(), value.size.height > 0 ? value.size.height : v * 9 / 16);
          _completeReady();
        }
        _notify();
      }));
      _subs.add(player.stream.height.listen((v) {
        if (v != null && v > 0) {
          value.size = Size(value.size.width > 0 ? value.size.width : v * 16 / 9, v.toDouble());
          _completeReady();
        }
        _notify();
      }));
      _subs.add(player.stream.error.listen((e) {
        value.hasError = true;
        _completeReady(error: e);
        _notify();
      }));
    }
    final ready = Completer<void>();
    _mkReady = ready;
    final resolved = await _resolvePlayUrl(rawUrl, hdrs);
    final tOpen = DateTime.now();
    await _player!.open(Media(resolved.url, httpHeaders: resolved.headers), play: play).timeout(const Duration(seconds: 5));
    lastOpenMs = DateTime.now().difference(tOpen).inMilliseconds;
    final tReady = DateTime.now();
    await ready.future.timeout(const Duration(seconds: 5), onTimeout: () => throw TimeoutException('media_kit init timeout'));
    lastReadyMs = DateTime.now().difference(tReady).inMilliseconds;
  }

  Future<void> _initMediaKit() async {
    await _openMediaKit(url, headers);
    value.isInitialized = true;
    value.hasError = false;
    _notify();
  }

  Future<void> _initAvPlayer() async {
    if (_disposed) throw StateError('disposed');
    final fUrl = fallbackUrl.isNotEmpty ? fallbackUrl : url;
    final resolved = await _resolvePlayUrl(fUrl, fUrl == url ? headers : const {});
    final c = vp.VideoPlayerController.networkUrl(Uri.parse(resolved.url), httpHeaders: resolved.headers);
    _fallback = c;
    c.addListener(() {
      if (_disposed || !identical(_fallback, c)) return;
      final v = c.value;
      value.isInitialized = v.isInitialized;
      value.hasError = v.hasError;
      value.isPlaying = v.isPlaying;
      value.position = v.position;
      value.duration = v.duration;
      value.size = v.size;
      value.completed = v.isCompleted;
      _notify();
    });
    try {
      final tOpen = DateTime.now();
      await c.initialize().timeout(const Duration(seconds: 8));
      lastOpenMs = DateTime.now().difference(tOpen).inMilliseconds;
      lastReadyMs = lastOpenMs;
      try {
        await c.setVolume(_muted ? 0 : _volume).timeout(const Duration(seconds: 2));
      } catch (_) {}
    } catch (e) {
      try { await c.dispose(); } catch (_) {}
      if (identical(_fallback, c)) _fallback = null;
      rethrow;
    }
    value.isInitialized = true;
    _notify();
  }

  Future<void> _releaseAv() async {
    final c = _fallback;
    _fallback = null;
    if (c != null) {
      try { await c.dispose(); } catch (_) {}
    }
  }

  Future<void> play() async {
    if (_fallback != null) {
      await _fallback!.play();
    } else if (_player != null) {
      await _player!.play();
    } else if (!_disposed) {
      // 无底层内核（测试/占位控制器）：同步意图状态，便于上层统一判断
      value.isPlaying = true;
      _notify();
    }
  }

  Future<void> pause() async {
    if (_fallback != null) {
      await _fallback!.pause();
    } else if (_player != null) {
      await _player!.pause();
    } else if (!_disposed) {
      value.isPlaying = false;
      _notify();
    }
  }

  Future<void> setLooping(bool loop) async {
    if (_fallback != null) {
      await _fallback!.setLooping(loop);
    } else {
      await _player?.setPlaylistMode(loop ? PlaylistMode.loop : PlaylistMode.none);
    }
  }

  Future<void> setMuted(bool m) async {
    _muted = m;
    if (_player != null) await _player!.setVolume(m ? 0 : 100 * _volume);
    if (_fallback != null) await _fallback!.setVolume(m ? 0 : _volume);
  }

  /// 音量 0..1（手势调节 / 持久化记忆）。
  double get volume => _volume;

  Future<void> setVolume(double v) async {
    _volume = v.clamp(0.0, 1.0);
    if (_player != null) await _player!.setVolume(_muted ? 0 : 100 * _volume);
    if (_fallback != null) await _fallback!.setVolume(_muted ? 0 : _volume);
  }

  /// 当前可切换的音轨（仅 libmpv 多音轨 mkf/ts 场景有值；AVPlayer 返回空）。
  List<MhAudioTrack> get audioTracks {
    final p = _player;
    if (p == null) return const [];
    try {
      return p.state.tracks.audio
          .where((t) => t.id != 'auto' && t.id != 'no')
          .map((t) => MhAudioTrack(t.id, t.title, t.language))
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  String get activeAudioTrackId {
    try {
      return _player?.state.track.audio.id ?? 'auto';
    } catch (_) {
      return 'auto';
    }
  }

  /// 切换音轨：成功返回 true；无该音轨或当前内核不支持返回 false。
  Future<bool> selectAudioTrack(String id) async {
    final p = _player;
    if (p == null) return false;
    try {
      for (final t in p.state.tracks.audio) {
        if (t.id == id) {
          await p.setAudioTrack(t);
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  double _speed = 1.0;
  double get playbackSpeed => _speed;

  Future<void> setPlaybackSpeed(double speed) async {
    _speed = speed;
    if (_fallback != null) {
      await _fallback!.setPlaybackSpeed(speed);
    } else {
      await _player?.setRate(speed);
    }
  }

  Future<void> seekTo(Duration pos) async {
    if (_fallback != null) {
      await _fallback!.seekTo(pos);
    } else {
      await _player?.seek(pos);
    }
  }

  Widget buildVideo({BoxFit fit = BoxFit.contain}) {
    if (_fallback != null) {
      return vp.VideoPlayer(_fallback!);
    }
    if (_vc == null) return const ColoredBox(color: Colors.black);
    return Video(controller: _vc!, controls: NoVideoControls, fit: fit, fill: Colors.black);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final s in _subs) {
      try { await s.cancel(); } catch (_) {}
    }
    _subs.clear();
    try { await _player?.dispose(); } catch (_) {}
    try { await _fallback?.dispose(); } catch (_) {}
    _player = null;
    _vc = null;
    _fallback = null;
    _listeners.clear();
  }
}
