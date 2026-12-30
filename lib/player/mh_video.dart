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
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  Size size = Size.zero;

  double get aspectRatio => size.height > 0 ? size.width / size.height : 0;
}

/// 播放器统一封装：优先 media_kit/libmpv，初始化失败自动回落到原生 video_player（AVPlayer）。
class MhVideoController {
  final String url;
  final Map<String, String> headers;
  final String fallbackUrl;
  final MhVideoValue value = MhVideoValue();
  final List<VoidCallback> _listeners = [];
  final List<StreamSubscription> _subs = [];

  Player? _player;
  VideoController? _vc;
  vp.VideoPlayerController? _fallback;
  bool _disposed = false;
  bool _usingFallback = false;
  bool _muted = true;
  bool get muted => _muted;

  MhVideoController._(this.url, this.headers, this.fallbackUrl);

  factory MhVideoController.networkUrl(Uri uri, {Map<String, String> httpHeaders = const {}, String fallbackUrl = ''}) {
    return MhVideoController._(uri.toString(), httpHeaders, fallbackUrl);
  }

  bool get usingFallback => _usingFallback;

  void addListener(VoidCallback fn) => _listeners.add(fn);
  void removeListener(VoidCallback fn) => _listeners.remove(fn);

  void _notify() {
    if (_disposed) return;
    for (final fn in List<VoidCallback>.from(_listeners)) {
      try { fn(); } catch (_) {}
    }
  }

  Future<void> initialize() async {
    try {
      await _initMediaKit();
    } catch (_) {
      await _teardownMediaKit();
      value.isInitialized = false;
      value.hasError = false;
      value.isPlaying = false;
      value.position = Duration.zero;
      value.duration = Duration.zero;
      value.size = Size.zero;
      await _initAvPlayer();
    }
  }

  Future<void> _teardownMediaKit() async {
    for (final s in _subs) {
      try { await s.cancel(); } catch (_) {}
    }
    _subs.clear();
    try { await _player?.dispose(); } catch (_) {}
    _player = null;
    _vc = null;
  }

  Future<void> _initMediaKit() async {
    final player = Player();
    _player = player;
    await player.setVolume(_muted ? 0 : 100);
    final vc = VideoController(player);
    _vc = vc;
    final ready = Completer<void>();
    _subs.add(player.stream.playing.listen((v) {
      value.isPlaying = v;
      _notify();
    }));
    _subs.add(player.stream.position.listen((v) {
      value.position = v;
      _notify();
    }));
    _subs.add(player.stream.duration.listen((v) {
      value.duration = v;
      if (v > Duration.zero && !ready.isCompleted) ready.complete();
      _notify();
    }));
    _subs.add(player.stream.width.listen((v) {
      if (v != null && v > 0) {
        value.size = Size(v.toDouble(), value.size.height > 0 ? value.size.height : v * 9 / 16);
        if (!ready.isCompleted) ready.complete();
      }
      _notify();
    }));
    _subs.add(player.stream.height.listen((v) {
      if (v != null && v > 0) {
        value.size = Size(value.size.width > 0 ? value.size.width : v * 16 / 9, v.toDouble());
        if (!ready.isCompleted) ready.complete();
      }
      _notify();
    }));
    _subs.add(player.stream.error.listen((e) {
      value.hasError = true;
      if (!ready.isCompleted) ready.completeError(StateError(e));
      _notify();
    }));
    var playUrl = url;
    var playHeaders = headers;
    try {
      final local = await LocalHlsProxy.instance.wrap(url, headers).timeout(const Duration(seconds: 6));
      if (local != url) {
        playUrl = local;
        playHeaders = const {};
      }
    } catch (_) {}
    await player.open(Media(playUrl, httpHeaders: playHeaders), play: false).timeout(const Duration(seconds: 10));
    await ready.future.timeout(const Duration(seconds: 10), onTimeout: () => throw TimeoutException('media_kit init timeout'));
    value.isInitialized = true;
    value.hasError = false;
    _notify();
  }

  Future<void> _initAvPlayer() async {
    if (_disposed) throw StateError('disposed');
    final fUrl = fallbackUrl.isNotEmpty ? fallbackUrl : url;
    final c = vp.VideoPlayerController.networkUrl(Uri.parse(fUrl), httpHeaders: fUrl == url ? headers : const {});
    _fallback = c;
    _usingFallback = true;
    c.addListener(() {
      if (_disposed) return;
      final v = c.value;
      value.isInitialized = v.isInitialized;
      value.hasError = v.hasError;
      value.isPlaying = v.isPlaying;
      value.position = v.position;
      value.duration = v.duration;
      value.size = v.size;
      _notify();
    });
    try {
      await c.initialize().timeout(const Duration(seconds: 12));
    await c.setVolume(_muted ? 0 : 1);
    } catch (e) {
      try { await c.dispose(); } catch (_) {}
      if (identical(_fallback, c)) _fallback = null;
      _usingFallback = false;
      rethrow;
    }
    value.isInitialized = true;
    _notify();
  }

  Future<void> play() async {
    if (_fallback != null) {
      await _fallback!.play();
    } else {
      await _player?.play();
    }
  }

  Future<void> pause() async {
    if (_fallback != null) {
      await _fallback!.pause();
    } else {
      await _player?.pause();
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
    if (_player != null) await _player!.setVolume(m ? 0 : 100);
    if (_fallback != null) await _fallback!.setVolume(m ? 0 : 1);
  }

  Future<void> setPlaybackSpeed(double speed) async {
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
