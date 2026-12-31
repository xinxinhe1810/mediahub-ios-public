import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../player/local_hls_proxy.dart';
import '../player/mh_video.dart';
import '../services/playback_resume.dart';

import '../api/mediahub_api.dart';
import '../models/models.dart';
import '../services/playback_settings.dart';
import '../services/route_prefs.dart';
import '../theme/tokens.dart';
import '../widgets/glass_surface.dart';
import '../widgets/privacy_eye.dart';

/// 全屏播放器（v4.3 设计稿 player / land / drawer + 手势/菜单增强）：
/// - 竖屏全屏播放：顶部标题/线路/锁屏/蒙眼/菜单，中部快退10s · 播放 · 快进10s，底部进度条与控制条；
/// - 横屏单列 222pt 选集抽屉：分段 chips + 剧集行（已下载预览/在线编号/当前集高亮）；
/// - 手势：左右滑快进快退、双击左右 ±10s、长按 2x 倍速、竖滑上半屏亮度 / 下半屏音量；
/// - 播放菜单：硬解/软解切换、倍速、字幕字号/描边/背景、音轨、连播开关；
/// - 切集按逻辑分集独立续播，进度按分集落盘；播完可自动连播下一集。
class PlayerPage extends StatefulWidget {
  final String url;
  final String title;
  final String sourceName;
  final String src;
  final String id;
  final Map<String, String> headers;
  final String route;
  final Duration initialPosition;
  final int initialEp;
  final List<Episode> episodes;
  final Set<int> doneEps;
  /// 传入已初始化的控制器时直接使用（保留公开接口兼容）。
  final MhVideoController? controller;
  const PlayerPage({
    super.key,
    required this.url,
    required this.title,
    required this.sourceName,
    this.src = '',
    this.id = '',
    this.headers = const {},
    this.route = 'proxy',
    this.initialPosition = Duration.zero,
    this.initialEp = 1,
    this.episodes = const [],
    this.doneEps = const {},
    this.controller,
  });

  /// 下一个逻辑集号（按 eps 顺序，无下一集返回 null）——与详情页连播判定共用。
  static int? nextEpisodeFor(List<Episode> eps, int cur) {
    for (var i = 0; i < eps.length; i++) {
      final no = eps[i].ep > 0 ? eps[i].ep : i + 1;
      if (no == cur) {
        if (i + 1 >= eps.length) return null;
        final next = eps[i + 1];
        return next.ep > 0 ? next.ep : i + 2;
      }
    }
    return null;
  }

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  late MhVideoController _controller;
  bool _ready = false;
  bool _error = false;
  bool _showOverlay = true;
  bool _playing = false;
  bool _locked = false;
  Timer? _hideTimer;
  List<SubtitleCue> _cues = const [];
  String? _cueText;
  bool _subtitlesOn = true;
  bool _muted = true;
  double _speed = 1.0;
  String _route = 'proxy';
  bool _seeking = false;
  double _seekValue = 0;
  int _lastSaveMs = 0;
  bool _ownsController = true;
  bool _switchingRoute = false;
  bool _epDrawerOpen = false;
  int _epRange = 0;
  int _curEp = 1;

  // ---- v4.3 增强：手势 / 播放菜单 / 解码 / 字幕样式 / 音轨 / 连播 ----
  String _decodePref = 'auto';
  double _volume = 1.0;
  double _brightness = 1.0;
  bool _menuOpen = false;
  bool _autoNext = true;
  bool _completed = false;
  bool _advanced = false; // 播放器是否已自动切到下一集
  int? _prefetchedEp;

  // 手势状态
  String? _hud;
  IconData? _hudIcon;
  Timer? _hudTimer;
  double _dragSeekSec = 0;
  bool _dragSeeking = false;
  double _vDragAcc = 0;
  bool _vDragVolume = false;
  double _vDragStartValue = 1.0;
  double _vDragStartY = 0;
  bool _vDragActive = false;
  bool _boost = false;
  double _boostPrevSpeed = 1.0;

  bool get _isLandscape => MediaQuery.of(context).orientation == Orientation.landscape;

  String get _displayTitle => widget.episodes.length > 1 && widget.title.isNotEmpty
      ? '${widget.title} · 第 $_curEp 集'
      : widget.title;

  String get _routeText {
    switch (_route) {
      case 'proxy':
        return '代理';
      case 'local':
        return '本地';
      case 'client':
        return '端侧';
      case 'direct':
      default:
        return '直连';
    }
  }

  String get _speedText => _speed == _speed.truncateToDouble() ? '${_speed.toInt()}×' : '$_speed×';

  int _epNoAt(int i) {
    final ep = widget.episodes[i];
    return ep.ep > 0 ? ep.ep : i + 1;
  }

  int get _curEpIndex {
    for (var i = 0; i < widget.episodes.length; i++) {
      if (_epNoAt(i) == _curEp) return i;
    }
    return -1;
  }

  Future<void> _switchEpisode(Episode ep) async {
    final targetEp = ep.ep > 0 ? ep.ep : 1;
    if (targetEp == _curEp || widget.src.isEmpty || widget.id.isEmpty) {
      setState(() => _epDrawerOpen = false);
      return;
    }
    // 先保存旧分集独立进度
    if (_ready) {
      await PlaybackResume.save(widget.src, widget.id, _controller.value.position, ep: _curEp, force: true);
    }
    setState(() {
      _epDrawerOpen = false;
      _switchingRoute = true;
      _menuOpen = false;
      _completed = false;
      _advanced = false;
    });
    final t0 = DateTime.now();
    try {
      final info = await MediaHubApi.instance.playInfo(widget.src, widget.id, ep: targetEp, epid: ep.id);
      final savedSec = await PlaybackResume.load(widget.src, widget.id, ep: targetEp);
      final nextCtrl = MhVideoController.networkUrl(Uri.parse(info.url), httpHeaders: info.headers, decodePref: _decodePref);
      await nextCtrl.initialize();
      await nextCtrl.setVolume(_volume);
      await nextCtrl.setMuted(_muted);
      await nextCtrl.setPlaybackSpeed(_speed);
      if (savedSec > 3) await nextCtrl.seekTo(Duration(seconds: savedSec));
      await nextCtrl.play();
      final oldCtrl = _controller;
      final ownedOld = _ownsController;
      if (!mounted) {
        await nextCtrl.dispose();
        return;
      }
      oldCtrl.removeListener(_onTick);
      if (ownedOld) await oldCtrl.dispose();
      _controller = nextCtrl;
      _ownsController = true;
      _controller.addListener(_onTick);
      MediaHubApi.instance.reportRoute(widget.src, 'video', info.route,
          DateTime.now().difference(t0).inMilliseconds, true,
          extra: {'kernel': nextCtrl.kernel, 'page': 'player_switch'});
      if (nextCtrl.degraded) _degradeToast(nextCtrl);
      setState(() {
        _curEp = targetEp;
        _epRange = ((targetEp - 1) ~/ 24).clamp(0, 999);
        _route = info.route;
        _ready = true;
        _playing = true;
        _error = false;
        _switchingRoute = false;
      });
      _prefetchNext(targetEp);
    } catch (_) {
      if (widget.src.isNotEmpty && widget.id.isNotEmpty) {
        MediaHubApi.instance.reportRoute(widget.src, 'video', _route,
            DateTime.now().difference(t0).inMilliseconds, false, extra: {'page': 'player_switch'});
      }
      if (mounted) setState(() => _switchingRoute = false);
    }
  }

  Future<void> _stepEpisode(int delta) async {
    if (widget.episodes.isEmpty) return;
    final idx = _curEpIndex;
    if (idx < 0) return;
    final next = idx + delta;
    if (next < 0 || next >= widget.episodes.length) return;
    await _switchEpisode(widget.episodes[next]);
  }

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    // 倍速/解码/字幕样式/音量/连播 读取持久化偏好（同步静态值，未 load 过则用默认）
    _speed = PlaybackSettings.speed;
    _decodePref = PlaybackSettings.decode;
    _volume = PlaybackSettings.volume;
    _autoNext = PlaybackSettings.autoNext;
    // 启动时 main() 已 load 过；冷启未 load 时异步补一次（不阻塞首帧）
    PlaybackSettings.ensureLoaded();
    _route = widget.route;
    _curEp = widget.initialEp > 0 ? widget.initialEp : 1;
    _epRange = ((_curEp - 1) ~/ 24).clamp(0, 999);
    final shared = widget.controller;
    if (shared != null && shared.value.isInitialized) {
      _controller = shared;
      _ownsController = false;
      _ready = true;
      _playing = shared.value.isPlaying;
      _controller.addListener(_onTick);
      _controller.play();
      _scheduleHide();
    } else {
      _controller = shared ?? MhVideoController.networkUrl(Uri.parse(widget.url), httpHeaders: widget.headers, decodePref: _decodePref);
      _ownsController = shared == null;
      _controller.addListener(_onTick);
      _startPlayback(_controller);
    }
    if (widget.src == 'av' && widget.id.isNotEmpty) {
      MediaHubApi.instance.avSubtitles(widget.id).then((cues) {
        if (mounted) _cues = cues;
      });
    }
  }

  Future<void> _afterReady(MhVideoController c) async {
    if (!mounted) return;
    Duration startPos = widget.initialPosition;
    if (startPos.inSeconds <= 2 && widget.src.isNotEmpty && widget.id.isNotEmpty) {
      startPos = Duration(seconds: await PlaybackResume.load(widget.src, widget.id, ep: _curEp));
    }
    if (startPos.inSeconds > 2 && c.value.duration.inSeconds > startPos.inSeconds + 2) {
      await c.seekTo(startPos);
    }
    await c.setVolume(_volume);
    await c.setMuted(_muted);
    if (_speed != 1.0) await c.setPlaybackSpeed(_speed);
    await c.play();
    if (!mounted) return;
    setState(() {
      _ready = true;
      _playing = true;
      _error = false;
      _completed = false;
      _advanced = false;
    });
    _scheduleHide();
    _prefetchNext(_curEp);
  }

  /// 预热下一集：只取 playInfo（命中客户端 LRU，后续切集不再等解析），失败静默忽略。
  /// 带宽占用可忽略（一次小 JSON 请求），不预拉 m3u8 分片。
  void _prefetchNext(int fromEp) {
    if (!_autoNext || widget.src.isEmpty || widget.id.isEmpty || widget.src == 'av') return;
    final idx = _curEpIndex;
    if (idx < 0 || idx + 1 >= widget.episodes.length) return;
    final nextEp = _epNoAt(idx + 1);
    if (_prefetchedEp == nextEp) return;
    _prefetchedEp = nextEp;
    final lineId = widget.episodes[idx + 1].id;
    MediaHubApi.instance
        .playInfo(widget.src, widget.id, ep: nextEp, epid: lineId.isEmpty ? null : lineId)
        .catchError((_) => PlayInfo('', const {}, 'proxy'));
  }

  void _degradeToast(MhVideoController c) {
    final wanted = PlaybackSettings.decodeLabel(_decodePref);
    final actual = c.kernel == 'av' ? '硬解' : '软解';
    _toast('$wanted失败，已自动降级$actual');
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg, style: const TextStyle(fontSize: 12)),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(milliseconds: 1600),
      backgroundColor: const Color(0xE61B1D29),
    ));
  }

  Future<void> _startPlayback(MhVideoController c) async {
    final t0 = DateTime.now();
    try {
      // v4.2: 起播前只做 HEAD 探测（本地直出流），不再通过 GET 试拉
      if (LocalHlsProxy.isHeadProbeCandidate(widget.url)) {
        await LocalHlsProxy.instance.headProbe(widget.url, widget.headers);
      }
      await c.initialize();
      if (widget.src.isNotEmpty && widget.id.isNotEmpty && _route.isNotEmpty) {
        MediaHubApi.instance.reportRoute(widget.src, 'video', _route,
            DateTime.now().difference(t0).inMilliseconds, true,
            extra: {'kernel': c.kernel, 'open_ms': c.lastOpenMs, 'ready_ms': c.lastReadyMs, 'page': 'player'});
      }
      if (c.degraded) _degradeToast(c);
      await _afterReady(c);
    } catch (_) {
      if (!mounted) return;
      if (widget.src.isNotEmpty && widget.id.isNotEmpty && _route.isNotEmpty) {
        MediaHubApi.instance.reportRoute(widget.src, 'video', _route,
            DateTime.now().difference(t0).inMilliseconds, false, extra: {'page': 'player'});
      }
      // 直连播不动时自动回落到 NAS 代理；代理本身失败再报错
      if (_route != 'proxy' && widget.src.isNotEmpty && widget.id.isNotEmpty) {
        if (!mounted) return;
        final fallback = MediaHubApi.playUrl(widget.src, widget.id, ep: widget.initialEp);
        _route = 'proxy';
        try {
          await c.openUrl(fallback, newHeaders: const {});
          _controller = c;
          if (c.degraded) _degradeToast(c);
          await _afterReady(c);
          return;
        } catch (_) {}
        try { c.removeListener(_onTick); await c.dispose(); } catch (_) {}
        final n = MhVideoController.networkUrl(Uri.parse(fallback), decodePref: _decodePref);
        _controller = n;
        n.addListener(_onTick);
        await _startPlayback(n);
        return;
      }
      // 两种解码内核都失败：给出可重试 / 换线的错误态
      setState(() {
        _error = true;
        _ready = false;
      });
    }
  }

  /// 错误态重试：用当前解码偏好重建控制器，从头播放。
  Future<void> _retry() async {
    if (_switchingRoute) return;
    setState(() {
      _error = false;
      _switchingRoute = true;
    });
    final old = _controller;
    final owned = _ownsController;
    old.removeListener(_onTick);
    if (owned) {
      try { await old.dispose(); } catch (_) {}
    }
    final n = MhVideoController.networkUrl(Uri.parse(widget.url), httpHeaders: widget.headers, decodePref: _decodePref);
    _controller = n;
    _ownsController = true;
    n.addListener(_onTick);
    if (mounted) setState(() => _switchingRoute = false);
    await _startPlayback(n);
  }

  /// 错误态换线：切到另一条播放线路（直连↔代理）再重试。
  Future<void> _retrySwitchRoute() async {
    if (widget.src.isNotEmpty && widget.id.isNotEmpty) {
      final target = _route == 'proxy' ? 'direct' : 'proxy';
      await RoutePrefs.setManualVideo(widget.src, target);
      final info = await MediaHubApi.instance.playInfo(widget.src, widget.id,
          ep: _curEp, forceProxy: target == 'proxy', forceDirect: target == 'direct');
      _route = info.route;
    }
    await _retry();
  }

  Future<void> _seekTo(double ms) async {
    final d = _controller.value.duration.inMilliseconds;
    if (d <= 0) return;
    await _controller.seekTo(Duration(milliseconds: ms.clamp(0, d).round()));
  }

  Future<void> _skipBy(int seconds) async {
    final d = _controller.value.duration;
    if (d <= Duration.zero) return;
    var target = _controller.value.position + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    if (target > d) target = d;
    await _controller.seekTo(target);
    _scheduleHide();
  }

  void _onTick() {
    if (!mounted) return;
    final v = _controller.value;
    final p = v.isPlaying;
    final pos = v.position;
    final t = pos.inMilliseconds / 1000.0;
    // 播完检测：completed 流 或 进度到达片尾（容差 400ms）
    final ended = v.completed ||
        (v.duration.inMilliseconds > 3000 &&
            pos.inMilliseconds >= v.duration.inMilliseconds - 400 &&
            !p);
    if (ended && _ready && !_completed && !_switchingRoute) {
      _handlePlaybackEnded();
    }
    if (widget.src.isNotEmpty && widget.id.isNotEmpty && pos.inSeconds > 0) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - _lastSaveMs >= 1000) {
        _lastSaveMs = now;
        // v4.2: 进度按分集隔离落盘，换集不串进度
        PlaybackResume.save(widget.src, widget.id, pos, ep: _curEp);
      }
    }
    final nextCue = _subtitlesOn ? subtitleTextAt(_cues, t) : null;
    if (p != _playing || nextCue != _cueText) {
      setState(() {
        _playing = p;
        _cueText = nextCue;
      });
    }
  }

  /// 播完事件：开启连播且还有下一集时自动切集，否则停留在片尾。
  Future<void> _handlePlaybackEnded() async {
    _completed = true;
    final idx = _curEpIndex;
    final canSwitch = widget.src.isNotEmpty && widget.id.isNotEmpty;
    if (_autoNext && canSwitch && idx >= 0 && idx + 1 < widget.episodes.length && !_switchingRoute) {
      _advanced = true;
      if (mounted) setState(() {});
      await _stepEpisode(1);
      return;
    }
    if (mounted) setState(() {});
  }

  Future<void> _applySpeed(double v, {bool persist = true}) async {
    _speed = v;
    if (persist) await PlaybackSettings.setSpeed(v);
    try {
      if (!_boost) await _controller.setPlaybackSpeed(v);
    } catch (_) {}
    if (mounted) {
      setState(() {});
      _scheduleHide();
    }
  }

  /// 解码切换：持久化偏好，用新内核重建播放器并保持进度（失败保留旧控制器并提示）。
  Future<void> _applyDecode(String pref) async {
    if (!PlaybackSettings.decodeOptions.contains(pref)) return;
    if (pref == _decodePref) {
      setState(() => _menuOpen = false);
      return;
    }
    setState(() {
      _decodePref = pref;
      _menuOpen = false;
    });
    await PlaybackSettings.setDecode(pref);
    if (!_ownsController) {
      // 外部注入的控制器不归本页重建，仅记录偏好
      _toast('解码偏好已保存：${PlaybackSettings.decodeLabel(pref)}');
      return;
    }
    final pos = _controller.value.position;
    final wasPlaying = _controller.value.isPlaying || _playing;
    setState(() => _switchingRoute = true);
    final next = MhVideoController.networkUrl(Uri.parse(widget.url), httpHeaders: widget.headers, decodePref: pref);
    try {
      await next.initialize();
      await next.setVolume(_volume);
      await next.setMuted(_muted);
      await next.setPlaybackSpeed(_speed);
      if (pos.inMilliseconds > 0) await next.seekTo(pos);
      if (wasPlaying) await next.play();
      final oldCtrl = _controller;
      final ownedOld = _ownsController;
      if (!mounted) {
        await next.dispose();
        return;
      }
      oldCtrl.removeListener(_onTick);
      if (ownedOld) await oldCtrl.dispose();
      _controller = next;
      _ownsController = true;
      _controller.addListener(_onTick);
      if (mounted) {
        setState(() {
          _switchingRoute = false;
          _ready = true;
          _error = false;
          _completed = false;
          _advanced = false;
        });
      }
      if (next.degraded) _degradeToast(next);
      _toast('已切换${PlaybackSettings.decodeLabel(pref)}（${next.kernel == 'av' ? 'AVPlayer' : 'libmpv'}）');
    } catch (_) {
      try { await next.dispose(); } catch (_) {}
      if (mounted) setState(() => _switchingRoute = false);
      _toast('${PlaybackSettings.decodeLabel(pref)}启动失败，可重试或换线');
    }
  }

  Future<void> _selectAudioTrack(MhAudioTrack t) async {
    final ok = await _controller.selectAudioTrack(t.id);
    if (ok) {
      if (mounted) setState(() {});
      _toast('已切换音轨：${t.label}');
    } else {
      _toast('当前内核不支持切换音轨');
    }
  }

  void _showHud(String text, {IconData? icon, int ms = 900}) {
    _hudTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _hud = text;
      _hudIcon = icon;
    });
    _hudTimer = Timer(Duration(milliseconds: ms), () {
      if (mounted) {
        setState(() {
          _hud = null;
          _hudIcon = null;
        });
      }
    });
  }

  DateTime? _lastTapAt;
  Offset? _lastTapPos;

  /// 双击识别（手动计时，避免 GestureDetector.onDoubleTap 让子级点击延迟 300ms）。
  void _handleTapUp(TapUpDetails d) {
    final now = DateTime.now();
    final last = _lastTapAt;
    final lastPos = _lastTapPos;
    if (last != null &&
        lastPos != null &&
        now.difference(last) < const Duration(milliseconds: 320) &&
        (lastPos - d.localPosition).distance < 48) {
      _lastTapAt = null;
      _lastTapPos = null;
      _doubleTapAt(d.localPosition);
      return;
    }
    _lastTapAt = now;
    _lastTapPos = d.localPosition;
  }

  void _doubleTapAt(Offset pos) {
    if (_locked || !_ready) return;
    final forward = pos.dx >= MediaQuery.of(context).size.width / 2;
    _skipBy(forward ? 10 : -10);
    _showHud(
      forward ? '快进 10 秒' : '快退 10 秒',
      icon: forward ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
    );
  }

  // ---- 长按 2x 倍速 ----
  void _beginBoost() {
    if (_boost || _locked || !_ready) return;
    _boost = true;
    _boostPrevSpeed = _speed;
    try { _controller.setPlaybackSpeed(2.0); } catch (_) {}
    _showHud('长按 2x 倍速播放中', icon: Icons.fast_forward_rounded, ms: 60000);
  }

  void _endBoost() {
    if (!_boost) return;
    _boost = false;
    try { _controller.setPlaybackSpeed(_boostPrevSpeed); } catch (_) {}
    _showHud('${_speedText} 倍速', ms: 600);
  }

  // ---- 左右滑快进/快退（松手生效）+ 竖滑亮度/音量 ----
  void _onHorizontalDragStart(DragStartDetails d) {
    if (_locked || !_ready || _epDrawerOpen || _menuOpen) return;
    if (_controller.value.duration.inMilliseconds <= 0) return;
    _dragSeeking = true;
    _dragSeekSec = 0;
    _hideTimer?.cancel();
  }

  void _onHorizontalDragUpdate(DragUpdateDetails d) {
    if (!_dragSeeking) return;
    final w = MediaQuery.of(context).size.width;
    if (w <= 0) return;
    // 整屏宽度 ≈ 90 秒，手感适中
    _dragSeekSec += (d.primaryDelta ?? 0) / w * 90;
    final target = _clampTarget(_controller.value.position.inMilliseconds + (_dragSeekSec * 1000).round());
    final sec = _dragSeekSec.round();
    _showHud(
      '${sec >= 0 ? '快进' : '快退'} ${sec.abs()} 秒 → ${_fmt(Duration(milliseconds: target))}',
      icon: sec >= 0 ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
      ms: 5000,
    );
  }

  Future<void> _onHorizontalDragEnd(DragEndDetails d) async {
    if (!_dragSeeking) return;
    _dragSeeking = false;
    final sec = _dragSeekSec.round();
    _dragSeekSec = 0;
    if (sec.abs() >= 1) {
      await _skipBy(sec);
      _showHud(
        '${sec >= 0 ? '快进' : '快退'} ${sec.abs()} 秒',
        icon: sec >= 0 ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
        ms: 700,
      );
    } else {
      _hudTimer?.cancel();
      if (mounted) setState(() => _hud = null);
    }
    _scheduleHide();
  }

  void _onVerticalDragStart(DragStartDetails d) {
    if (_locked || _epDrawerOpen || _menuOpen) return;
    _vDragActive = true;
    _vDragAcc = 0;
    _vDragStartY = d.localPosition.dy;
    final h = MediaQuery.of(context).size.height;
    // 上半屏调亮度，下半屏调音量
    _vDragVolume = _vDragStartY >= h / 2;
    _vDragStartValue = _vDragVolume ? _volume : _brightness;
    _hideTimer?.cancel();
  }

  void _onVerticalDragUpdate(DragUpdateDetails d) {
    if (!_vDragActive) return;
    final h = MediaQuery.of(context).size.height;
    if (h <= 0) return;
    _vDragAcc += -(d.primaryDelta ?? 0) / (h * 0.5);
    final v = (_vDragStartValue + _vDragAcc).clamp(0.0, 1.0);
    if (_vDragVolume) {
      setState(() => _volume = v);
      if (_muted && v > 0) {
        _muted = false;
        _controller.setMuted(false);
      }
      _controller.setVolume(v);
      PlaybackSettings.setVolume(v);
      _showHud('音量 ${(v * 100).round()}%', icon: v <= 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded, ms: 700);
    } else {
      setState(() => _brightness = v);
      _showHud('亮度 ${(v * 100).round()}%', icon: Icons.brightness_6_rounded, ms: 700);
    }
  }

  Future<void> _onVerticalDragEnd(DragEndDetails d) async {
    if (!_vDragActive) return;
    _vDragActive = false;
    // 竖屏从顶部区域快速下滑仍可关闭播放器（保留原手势）
    if (!_isLandscape &&
        _vDragStartY < MediaQuery.of(context).size.height * 0.3 &&
        (d.primaryVelocity ?? 0) > 500) {
      await _close();
      return;
    }
    _scheduleHide();
  }

  int _clampTarget(int ms) {
    final d = _controller.value.duration.inMilliseconds;
    if (d <= 0) return ms < 0 ? 0 : ms;
    return ms.clamp(0, d);
  }

  void _toggleMenu() {
    if (_locked) return;
    setState(() {
      _menuOpen = !_menuOpen;
      if (_menuOpen) _showOverlay = true;
    });
    if (_menuOpen) {
      _hideTimer?.cancel();
    } else {
      _scheduleHide();
    }
  }

  void _toggleOrientation() {
    final landscape = _isLandscape;
    SystemChrome.setPreferredOrientations(landscape
        ? const [DeviceOrientation.portraitUp]
        : const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _showOverlay = false);
    });
  }

  void _toggleOverlay() {
    if (_locked) return;
    setState(() {
      _showOverlay = !_showOverlay;
      if (!_showOverlay) _menuOpen = false;
    });
    if (_showOverlay) {
      _scheduleHide();
    } else {
      _hideTimer?.cancel();
    }
  }

  Future<void> _close() async {
    if (widget.src.isNotEmpty && widget.id.isNotEmpty && _ready) {
      await PlaybackResume.save(widget.src, widget.id, _controller.value.position, ep: _curEp, force: true);
    }
    await _controller.pause();
    if (!mounted) return;
    Navigator.of(context).maybePop({
      'route': _route,
      'ep': _curEp,
      'completed': _completed,
      'advanced': _advanced,
    });
  }

  Future<void> _toggleRoute() async {
    if (_switchingRoute || widget.src.isEmpty || widget.id.isEmpty) return;
    if (_route != 'direct' && _route != 'proxy') return;
    final prev = _route;
    final target = prev == 'proxy' ? 'direct' : 'proxy';
    final pos = _controller.value.position;
    final wasPlaying = _controller.value.isPlaying;
    setState(() => _switchingRoute = true);
    try {
      await RoutePrefs.setManualVideo(widget.src, target);
      PlayInfo info;
      try {
        info = await MediaHubApi.instance.playInfo(widget.src, widget.id,
            ep: widget.initialEp, forceProxy: target == 'proxy', forceDirect: target == 'direct');
      } catch (_) {
        info = PlayInfo(MediaHubApi.playUrl(widget.src, widget.id, ep: widget.initialEp), const {}, target);
      }
      var actual = info.route == 'proxy' ? 'proxy' : (info.route == 'local' ? 'local' : 'direct');
      try {
        await _controller.openUrl(info.url, newHeaders: info.headers);
      } catch (_) {
        if (target != 'direct') rethrow;
        // 直连失败自动回落代理
        final fb = MediaHubApi.playUrl(widget.src, widget.id, ep: widget.initialEp);
        await _controller.openUrl(fb, newHeaders: const {});
        actual = 'proxy';
        await RoutePrefs.setManualVideo(widget.src, actual);
      }
      await _controller.seekTo(pos);
      if (wasPlaying) await _controller.play();
      if (mounted) setState(() { _route = actual; _switchingRoute = false; });
      _scheduleHide();
    } catch (_) {
      await RoutePrefs.setManualVideo(widget.src, prev);
      if (mounted) setState(() => _switchingRoute = false);
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _hudTimer?.cancel();
    _controller.removeListener(_onTick);
    if (_ownsController) _controller.dispose();
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = _controller.value;
    final pad = MediaQuery.of(context).padding;
    final land = _isLandscape;
    final showChrome = _showOverlay && !_locked;
    return Scaffold(
      backgroundColor: const Color(0xFF050507),
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggleOverlay,
        onTapUp: _handleTapUp,
        onLongPressStart: (_) => _beginBoost(),
        onLongPressEnd: (_) => _endBoost(),
        onLongPressCancel: _endBoost,
        onHorizontalDragStart: _onHorizontalDragStart,
        onHorizontalDragUpdate: _onHorizontalDragUpdate,
        onHorizontalDragEnd: _onHorizontalDragEnd,
        onVerticalDragStart: _onVerticalDragStart,
        onVerticalDragUpdate: _onVerticalDragUpdate,
        onVerticalDragEnd: _onVerticalDragEnd,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 播放画面
            Center(
              child: _error
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.error_outline_rounded, color: Colors.white54, size: 40),
                        const SizedBox(height: 10),
                        const Text('播放失败，稍后重试', style: TextStyle(color: Colors.white70, fontSize: 13)),
                        const SizedBox(height: 12),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _softPillAction('重试', _retry, key: const ValueKey('player-retry')),
                            const SizedBox(width: 8),
                            _softPillAction('换一条线路', _retrySwitchRoute, key: const ValueKey('player-switch-route')),
                          ],
                        ),
                      ],
                    )
                  : !_ready
                      ? const CupertinoActivityIndicator(radius: 16, color: Colors.white)
                      : PrivacyVideo(
                          child: AspectRatio(
                            aspectRatio: v.aspectRatio > 0 ? v.aspectRatio : 16 / 9,
                            child: _controller.buildVideo(),
                          ),
                        ),
            ),
            // 亮度蒙层（上半屏竖滑调亮度）
            if (_brightness < 1.0)
              Positioned.fill(
                child: IgnorePointer(
                  child: ColoredBox(color: Colors.black.withValues(alpha: (1 - _brightness).clamp(0.0, 0.72))),
                ),
              ),
            // 上下压暗渐变（设计稿 cinema 蒙层）
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 200),
                  opacity: showChrome ? 1 : 0,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        stops: const [0, .27, .49, 1],
                        colors: [
                          const Color(0xFF03100A).withValues(alpha: .72),
                          Colors.transparent,
                          Colors.transparent,
                          const Color(0xFF02090B).withValues(alpha: .91),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // 顶部：返回 · 标题 · 线路 · 锁屏 · 蒙眼
            Positioned(
              left: pad.left + (land ? 22 : 12),
              right: pad.right + (land ? 22 : 12),
              top: pad.top + (land ? 8 : 10),
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 200),
                opacity: _locked || _showOverlay ? 1 : 0,
                child: IgnorePointer(
                  ignoring: !(_locked || _showOverlay),
                  child: Row(
                    children: [
                      _topRound(Icons.arrow_back_ios_new_rounded, _close),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            shadows: [Shadow(color: Color(0x55000000), blurRadius: 4)],
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: (_route == 'direct' || _route == 'proxy') && !_switchingRoute ? _toggleRoute : null,
                          child: _softPill(
                            _switchingRoute ? '切换中…' : '线路 1 · ${_route == 'local' ? '本地' : '自动$_routeText'}${(_route == 'direct' || _route == 'proxy') ? ' ⇄' : ''}',
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      _topRound(
                        _menuOpen ? Icons.close_rounded : Icons.tune_rounded,
                        _toggleMenu,
                        key: const ValueKey('player-menu-btn'),
                      ),
                      const SizedBox(width: 2),
                      _topRound(_locked ? Icons.lock_rounded : Icons.lock_open_rounded, () {
                        setState(() => _locked = !_locked);
                        if (!_locked) _scheduleHide();
                      }),
                      const SizedBox(width: 2),
                      const SizedBox(width: 40, height: 40, child: PrivacyEyeButton(dark: true)),
                    ],
                  ),
                ),
              ),
            ),
            // 中部：快退 10s · 播放/暂停 · 快进 10s
            Center(
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 180),
                opacity: showChrome && _ready ? 1 : 0,
                child: IgnorePointer(
                  ignoring: !showChrome || !_ready,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _stepButton(Icons.replay_10_rounded, '快退 10 秒', () => _skipBy(-10), land),
                      SizedBox(width: land ? 27 : 22),
                      _transportPlay(),
                      SizedBox(width: land ? 27 : 22),
                      _stepButton(Icons.forward_10_rounded, '快进 10 秒', () => _skipBy(10), land),
                    ],
                  ),
                ),
              ),
            ),
            // 底部进度条与控制条
            Positioned(
              left: pad.left + (land ? 36 : 19),
              right: pad.right + (land ? 36 : 19),
              bottom: pad.bottom + (land ? 9 : 24),
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 200),
                opacity: showChrome ? 1 : 0,
                child: IgnorePointer(
                  ignoring: !showChrome,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // aux：静音 · 旋转
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          _iconGlass(
                            _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                            () async {
                              setState(() => _muted = !_muted);
                              await _controller.setMuted(_muted);
                              _scheduleHide();
                            },
                          ),
                          const SizedBox(width: 6),
                          _iconGlass(
                            land ? Icons.stay_current_portrait_rounded : Icons.screen_rotation_rounded,
                            _toggleOrientation,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      // 时间轴
                      Row(
                        children: [
                          Text(_fmt(v.position), style: _timeStyle),
                          Expanded(
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 2.5,
                                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                                overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
                                activeTrackColor: AppColors.accent,
                                inactiveTrackColor: const Color(0x33FFFFFF),
                                thumbColor: Colors.white,
                                overlayColor: AppColors.accent.withValues(alpha: .22),
                              ),
                              child: Slider(
                                value: (_seeking ? _seekValue : v.position.inMilliseconds.toDouble())
                                    .clamp(0, v.duration.inMilliseconds > 0 ? v.duration.inMilliseconds.toDouble() : 1),
                                max: (v.duration.inMilliseconds > 0 ? v.duration.inMilliseconds.toDouble() : 1),
                                onChangeStart: (x) {
                                  setState(() { _seeking = true; _seekValue = x; });
                                  _hideTimer?.cancel();
                                },
                                onChanged: (x) => setState(() => _seekValue = x),
                                onChangeEnd: (x) async {
                                  await _seekTo(x);
                                  if (mounted) setState(() => _seeking = false);
                                  _scheduleHide();
                                },
                              ),
                            ),
                          ),
                          Text(_fmt(v.duration), style: _timeStyle),
                        ],
                      ),
                      const SizedBox(height: 2),
                      // deck：上一集 · 选集 · 下一集 · 倍速 · 字幕
                      Row(
                        mainAxisAlignment: land ? MainAxisAlignment.center : MainAxisAlignment.spaceBetween,
                        children: [
                          _deckText('上一集', () => _stepEpisode(-1)),
                          SizedBox(width: land ? 14 : 2),
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: widget.episodes.isEmpty
                                ? null
                                : () => setState(() => _epDrawerOpen = !_epDrawerOpen),
                            child: _softPill('选集 $_curEp/${widget.episodes.isEmpty ? 1 : widget.episodes.length}'),
                          ),
                          SizedBox(width: land ? 14 : 2),
                          _deckText('下一集', () => _stepEpisode(1)),
                          SizedBox(width: land ? 14 : 2),
                          _deckText(_speedText, () async {
                            const speeds = PlaybackSettings.speedOptions;
                            final idx = speeds.indexOf(_speed);
                            final next = speeds[(idx + 1) % speeds.length];
                            await _applySpeed(next);
                          }),
                          SizedBox(width: land ? 14 : 2),
                          if (widget.src == 'av' || widget.episodes.isNotEmpty)
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                setState(() {
                                  _subtitlesOn = !_subtitlesOn;
                                  _cueText = _subtitlesOn
                                      ? subtitleTextAt(_cues, _controller.value.position.inMilliseconds / 1000.0)
                                      : null;
                                });
                                _scheduleHide();
                              },
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                                child: Icon(
                                  Icons.closed_caption_rounded,
                                  color: _subtitlesOn ? Colors.white : Colors.white38,
                                  size: 20,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // 字幕（字号/描边/背景 跟随播放设置）
            if (_subtitlesOn && (_cueText ?? '').isNotEmpty)
              Positioned(
                left: 16 + pad.left,
                right: 16 + pad.right,
                bottom: land ? 26 : 148,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: PlaybackSettings.subBg ? const Color(0xB3000000) : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _cueText ?? '',
                        textAlign: TextAlign.center,
                        style: _cueStyle(),
                      ),
                    ),
                  ),
                ),
              ),
            // 手势/操作轻提示浮层（快进秒数 / 音量 / 亮度 / 2x）
            if (_hud != null)
              Positioned(
                top: pad.top + (land ? 54 : 86),
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                      decoration: BoxDecoration(
                        color: const Color(0xCC101219),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: const Color(0x26FFFFFF)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_hudIcon != null) ...[
                            Icon(_hudIcon, color: Colors.white, size: 16),
                            const SizedBox(width: 7),
                          ],
                          Text(
                            _hud ?? '',
                            style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            // 播放菜单（右上收起式面板）：解码 / 倍速 / 字幕样式 / 音轨 / 连播
            if (_menuOpen && !_locked) _buildPlayerMenu(pad, land),
            // 选集抽屉遮罩
            if (_epDrawerOpen && widget.episodes.isNotEmpty)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => _epDrawerOpen = false),
                  child: const ColoredBox(color: Color(0x22000000)),
                ),
              ),
            // 选集抽屉：设计稿 drawer 单列 222pt
            if (_epDrawerOpen && widget.episodes.isNotEmpty)
              Positioned(
                top: 0,
                right: 0,
                bottom: 0,
                width: 222,
                child: GlassContainer(
                  borderRadius: const BorderRadius.horizontal(left: Radius.circular(22)),
                  blur: 22,
                  color: const Color(0xE6101218),
                  child: SafeArea(
                    left: false,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 6, 4),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '选集 · 第 $_curEp 集',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                                ),
                              ),
                              InkWell(
                                customBorder: const CircleBorder(),
                                onTap: () => setState(() => _epDrawerOpen = false),
                                child: const SizedBox(
                                  width: 34,
                                  height: 34,
                                  child: Icon(Icons.close_rounded, color: Colors.white70, size: 18),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (widget.episodes.length > 24)
                          SizedBox(
                            height: 28,
                            child: Row(
                              children: [
                                for (var idx = 0; idx < (widget.episodes.length / 24).ceil(); idx++) ...[
                                  Expanded(
                                    child: GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onTap: () => setState(() => _epRange = idx),
                                      child: Container(
                                        margin: const EdgeInsets.symmetric(horizontal: 1),
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: idx == _epRange ? AppColors.accent.withValues(alpha: .22) : Colors.transparent,
                                          borderRadius: BorderRadius.circular(13),
                                        ),
                                        child: Text(
                                          '${idx * 24 + 1}–${((idx + 1) * 24).clamp(1, widget.episodes.length)}',
                                          style: TextStyle(
                                            color: idx == _epRange ? AppColors.accent : Colors.white60,
                                            fontSize: 10,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        const SizedBox(height: 4),
                        Expanded(
                          child: ListView.builder(
                            padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                            itemCount: ((widget.episodes.length - _epRange * 24).clamp(0, 24)),
                            itemBuilder: (_, j) {
                              final i = _epRange * 24 + j;
                              final ep = widget.episodes[i];
                              final epNo = _epNoAt(i);
                              final active = epNo == _curEp;
                              final dl = widget.doneEps.contains(epNo);
                              return GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => _switchEpisode(ep),
                                child: Container(
                                  margin: const EdgeInsets.only(bottom: 3),
                                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: active ? AppColors.accent.withValues(alpha: .18) : Colors.transparent,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Row(
                                    children: [
                                      _epArt(epNo, dl),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              '第 $epNo 集',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: active ? AppColors.accent : Colors.white,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            const SizedBox(height: 3),
                                            Text(
                                              active ? (dl ? '正在播放 · 已下载' : '正在播放') : (dl ? '已下载' : '在线'),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: active ? AppColors.accent : Colors.white54,
                                                fontSize: 10,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (_locked)
              const Positioned(
                bottom: 86,
                left: 0,
                right: 0,
                child: Center(
                  child: Text('已锁定 · 解锁后可使用关闭手势', style: TextStyle(color: Colors.white54, fontSize: 10)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  TextStyle _cueStyle() {
    const stroke = [
      Shadow(offset: Offset(-1, -1), blurRadius: 2, color: Colors.black),
      Shadow(offset: Offset(1, -1), blurRadius: 2, color: Colors.black),
      Shadow(offset: Offset(-1, 1), blurRadius: 2, color: Colors.black),
      Shadow(offset: Offset(1, 1), blurRadius: 2, color: Colors.black),
      Shadow(offset: Offset(0, 2), blurRadius: 3, color: Colors.black),
    ];
    return TextStyle(
      color: Colors.white,
      fontSize: PlaybackSettings.subtitleFontSize,
      height: 1.35,
      fontWeight: FontWeight.w600,
      shadows: PlaybackSettings.subStroke ? stroke : null,
    );
  }

  Widget _menuTitle(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 10, 2, 6),
        child: Text(t, style: const TextStyle(color: Colors.white54, fontSize: 10, fontWeight: FontWeight.w700, letterSpacing: .4)),
      );

  Widget _menuChip(String label, bool on, VoidCallback onTap, {Key? key}) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: Container(
        constraints: const BoxConstraints(minHeight: 30),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: on ? AppColors.accent.withValues(alpha: .24) : const Color(0x1FFFFFFF),
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: on ? AppColors.accent : const Color(0x22FFFFFF)),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: on ? AppColors.accent : Colors.white,
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _menuSwitchRow(String label, bool value, ValueChanged<bool> onChanged, {Key? key}) {
    return Row(
      children: [
        Expanded(child: Text(label, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w500))),
        Transform.scale(
          scale: .74,
          child: Switch(
            key: key,
            value: value,
            activeColor: AppColors.accent,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }

  /// 右上角播放设置面板（不占主控制条：解码 / 倍速 / 字幕 / 音轨 / 连播）。
  Widget _buildPlayerMenu(EdgeInsets pad, bool land) {
    final tracks = _controller.audioTracks;
    final activeId = _controller.activeAudioTrackId;
    final selectedSubSize = PlaybackSettings.subSize;
    return Positioned(
      top: pad.top + (land ? 8 : 10) + 46,
      right: pad.right + (land ? 22 : 12),
      width: land ? 300 : 258,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * .8),
        child: GlassContainer(
          borderRadius: BorderRadius.circular(18),
          blur: 22,
          color: const Color(0xE6101218),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text('播放设置', style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700)),
                    ),
                    InkWell(
                      key: const ValueKey('player-menu-close'),
                      onTap: () => setState(() => _menuOpen = false),
                      customBorder: const CircleBorder(),
                      child: const SizedBox(
                        width: 30,
                        height: 30,
                        child: Icon(Icons.close_rounded, color: Colors.white70, size: 17),
                      ),
                    ),
                  ],
                ),
                _menuTitle('解码方式'),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final d in PlaybackSettings.decodeOptions)
                      _menuChip(
                        PlaybackSettings.decodeLabel(d),
                        _decodePref == d,
                        () => _applyDecode(d),
                        key: ValueKey('decode-$d'),
                      ),
                  ],
                ),
                _menuTitle('倍速'),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final s in PlaybackSettings.speedOptions)
                      _menuChip(
                        s == s.truncateToDouble() ? '${s.toInt()}×' : '$s×',
                        _speed == s,
                        () => _applySpeed(s),
                        key: ValueKey('speed-$s'),
                      ),
                  ],
                ),
                _menuTitle('字幕'),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (var i = 0; i < PlaybackSettings.subSizeLabels.length; i++)
                      _menuChip(
                        PlaybackSettings.subSizeLabels[i],
                        selectedSubSize == i,
                        () {
                          setState(() => PlaybackSettings.subSize = i);
                          PlaybackSettings.setSubSize(i);
                        },
                        key: ValueKey('subsize-$i'),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                _menuSwitchRow(
                  '字幕描边',
                  PlaybackSettings.subStroke,
                  (v) {
                    setState(() => PlaybackSettings.subStroke = v);
                    PlaybackSettings.setSubStroke(v);
                  },
                  key: const ValueKey('sub-stroke'),
                ),
                _menuSwitchRow(
                  '字幕背景',
                  PlaybackSettings.subBg,
                  (v) {
                    setState(() => PlaybackSettings.subBg = v);
                    PlaybackSettings.setSubBg(v);
                  },
                  key: const ValueKey('sub-bg'),
                ),
                _menuSwitchRow(
                  '播完自动连播下一集',
                  _autoNext,
                  (v) {
                    setState(() => _autoNext = v);
                    PlaybackSettings.setAutoNext(v);
                  },
                  key: const ValueKey('auto-next'),
                ),
                if (tracks.length > 1) ...[
                  _menuTitle('音轨'),
                  for (final t in tracks)
                    InkWell(
                      key: ValueKey('audio-track-${t.id}'),
                      onTap: () => _selectAudioTrack(t),
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 4),
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
                        decoration: BoxDecoration(
                          color: activeId == t.id ? AppColors.accent.withValues(alpha: .2) : const Color(0x14FFFFFF),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          children: [
                            Icon(activeId == t.id ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                                color: activeId == t.id ? AppColors.accent : Colors.white54, size: 14),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                t.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: activeId == t.id ? AppColors.accent : Colors.white,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  static const TextStyle _timeStyle = TextStyle(
    color: Colors.white70,
    fontSize: 11,
  );

  Widget _topRound(IconData icon, VoidCallback onTap, {Key? key}) {
    return InkWell(
      key: key,
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Container(
        width: 40,
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: const Color(0x55151726),
          shape: BoxShape.circle,
          border: Border.all(color: const Color(0x22FFFFFF)),
        ),
        child: Icon(icon, color: Colors.white, size: 18),
      ),
    );
  }

  Widget _softPillAction(String text, VoidCallback onTap, {Key? key}) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: _softPill(text),
    );
  }

  Widget _iconGlass(IconData icon, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Container(
        width: 34,
        height: 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: const Color(0x55151726),
          shape: BoxShape.circle,
          border: Border.all(color: const Color(0x22FFFFFF)),
        ),
        child: Icon(icon, color: Colors.white, size: 18),
      ),
    );
  }

  Widget _softPill(String text) {
    return Container(
      constraints: const BoxConstraints(minHeight: 30),
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0x801B1D29),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0x2BFFFFFF)),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w600, height: 1.15),
      ),
    );
  }

  Widget _deckText(String text, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        constraints: const BoxConstraints(minWidth: 44, minHeight: 32),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Text(
          text,
          style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w600, height: 1.1),
        ),
      ),
    );
  }

  Widget _transportPlay() {
    return InkWell(
      onTap: () async {
        if (_playing) {
          await _controller.pause();
        } else {
          await _controller.play();
        }
        _scheduleHide();
      },
      customBorder: const CircleBorder(),
      child: Container(
        width: 54,
        height: 54,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: const Color(0x64151622),
          shape: BoxShape.circle,
          border: Border.all(color: const Color(0x2BFFFFFF)),
          boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 12)],
        ),
        child: Icon(_playing ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white, size: 32),
      ),
    );
  }

  Widget _stepButton(IconData icon, String label, VoidCallback onTap, bool land) {
    return InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 48,
            height: 48,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: const Color(0x64151622),
              shape: BoxShape.circle,
              border: Border.all(color: const Color(0x2BFFFFFF)),
            ),
            child: Icon(icon, color: Colors.white, size: 28),
          ),
          if (land) ...[
            const SizedBox(height: 5),
            Text(label, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w500)),
          ],
        ],
      ),
    );
  }

  Widget _epArt(int epNo, bool dl) {
    final hasThumb = dl && widget.src.isNotEmpty && widget.id.isNotEmpty && widget.title.isNotEmpty;
    return ClipRRect(
      borderRadius: BorderRadius.circular(7),
      child: SizedBox(
        width: 68,
        height: 38,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (hasThumb)
              Image.network(
                MediaHubApi.epThumbUrl(widget.src, widget.id, epNo, widget.title),
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => _epNumBox(epNo),
              )
            else
              _epNumBox(epNo),
            if (dl)
              Positioned(
                right: 3,
                top: 3,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                  decoration: BoxDecoration(color: const Color(0xCC145C48), borderRadius: BorderRadius.circular(999)),
                  child: const Text('本地', style: TextStyle(color: Colors.white, fontSize: 8, fontWeight: FontWeight.w700, height: 1.1)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _epNumBox(int epNo) {
    return Container(
      alignment: Alignment.center,
      color: const Color(0x261B1D29),
      child: Text('$epNo', style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600)),
    );
  }

  String _fmt(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }
}
