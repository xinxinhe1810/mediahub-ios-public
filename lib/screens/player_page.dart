import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../player/mh_video.dart';
import '../services/playback_resume.dart';

import '../api/mediahub_api.dart';
import '../services/route_prefs.dart';
import '../theme/tokens.dart';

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
  /// 传入已初始化的内联播放器控制器时直接复用，全屏不再重新加载。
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
    this.controller,
  });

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

  bool get _isLandscape => MediaQuery.of(context).orientation == Orientation.landscape;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _route = widget.route;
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
      _controller = shared ?? MhVideoController.networkUrl(Uri.parse(widget.url), httpHeaders: widget.headers);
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
    if (widget.initialPosition.inSeconds > 2 && c.value.duration.inSeconds > widget.initialPosition.inSeconds + 2) {
      await c.seekTo(widget.initialPosition);
    }
    await c.play();
    if (!mounted) return;
    setState(() {
      _ready = true;
      _playing = true;
      _error = false;
    });
    _scheduleHide();
  }

  Future<void> _startPlayback(MhVideoController c) async {
    final t0 = DateTime.now();
    try {
      await c.initialize();
      if (widget.src.isNotEmpty && widget.id.isNotEmpty && _route.isNotEmpty) {
        MediaHubApi.instance.reportRoute(widget.src, 'video', _route,
            DateTime.now().difference(t0).inMilliseconds, true,
            extra: {'kernel': c.kernel, 'open_ms': c.lastOpenMs, 'ready_ms': c.lastReadyMs, 'page': 'player'});
      }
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
          await _afterReady(c);
          return;
        } catch (_) {}
        try { c.removeListener(_onTick); await c.dispose(); } catch (_) {}
        final n = MhVideoController.networkUrl(Uri.parse(fallback));
        _controller = n;
        n.addListener(_onTick);
        await _startPlayback(n);
        return;
      }
      setState(() => _error = true);
    }
  }

  Future<void> _seekTo(double ms) async {
    final d = _controller.value.duration.inMilliseconds;
    if (d <= 0) return;
    await _controller.seekTo(Duration(milliseconds: ms.clamp(0, d).round()));
  }

  void _onTick() {
    if (!mounted) return;
    final p = _controller.value.isPlaying;
    final pos = _controller.value.position;
    final t = pos.inMilliseconds / 1000.0;
    if (widget.src.isNotEmpty && widget.id.isNotEmpty && pos.inSeconds > 0) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - _lastSaveMs >= 1000) {
        _lastSaveMs = now;
        PlaybackResume.save(widget.src, widget.id, pos);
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
    setState(() => _showOverlay = !_showOverlay);
    if (_showOverlay) _scheduleHide();
  }

  Future<void> _close() async {
    await _controller.pause();
    if (mounted) Navigator.of(context).maybePop({'route': _route});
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
    final routeLabel = _route == 'proxy' ? '代理' : (_route == 'local' ? '本地' : '直连');
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggleOverlay,
        onVerticalDragEnd: (d) {
          // 横屏时禁用下滑关闭，避免和横屏手势冲突；竖屏才允许下滑关闭
          if (_locked || _isLandscape) return;
          if ((d.primaryVelocity ?? 0) > 320) _close();
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: _error
                  ? const Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.error_outline_rounded, color: Colors.white54, size: 40),
                        SizedBox(height: 10),
                        Text('播放失败，稍后重试', style: TextStyle(color: Colors.white70, fontSize: 13)),
                      ],
                    )
                  : !_ready
                      ? const CupertinoActivityIndicator(radius: 16, color: Colors.white)
                      : AspectRatio(aspectRatio: v.aspectRatio > 0 ? v.aspectRatio : 16 / 9, child: _controller.buildVideo()),
            ),
            // 左上角返回
            Positioned(
              left: pad.left + 8,
              top: pad.top + 4,
              child: _glassIcon(Icons.arrow_back_ios_new_rounded, _close),
            ),
            // 旋转按钮：竖屏↔横屏；横屏时禁用下滑关闭
            Positioned(
              left: pad.left + 52,
              top: pad.top + 4,
              child: _glassIcon(_isLandscape ? Icons.stay_current_portrait_rounded : Icons.screen_rotation_rounded, _toggleOrientation),
            ),
            // 右上角蒙层：直连/线路 标记 + 更多；4 秒后淡出，不拦截播放手势
            Positioned(
              right: pad.right + 54,
              top: pad.top + 4,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 220),
                opacity: _showOverlay && !_locked ? 1 : 0,
                child: IgnorePointer(
                  ignoring: !_showOverlay || _locked,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: (_route == 'direct' || _route == 'proxy') && !_switchingRoute ? _toggleRoute : null,
                        child: _overlayTag(
                          _switchingRoute ? '切换中…' : '$routeLabel${(_route == 'direct' || _route == 'proxy') ? ' ⇄' : ''}',
                          _route == 'proxy' ? const Color(0xFF8A5A12) : AppColors.brand,
                          big: true,
                        ),
                      ),
                      const SizedBox(width: 6),
                      _overlayTag('线路 1', const Color(0x99000000), big: true),
                      const SizedBox(width: 6),
                    ],
                  ),
                ),
              ),
            ),
            // 锁屏按钮：锁定后手势关闭全部禁用，按钮常驻可解锁
            Positioned(
              right: pad.right + 10,
              top: pad.top + 4,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 180),
                opacity: _locked || _showOverlay ? 1 : 0,
                child: IgnorePointer(
                  ignoring: !(_locked || _showOverlay),
                  child: _glassIcon(_locked ? Icons.lock_rounded : Icons.lock_open_rounded, () {
                    setState(() => _locked = !_locked);
                    if (!_locked) _scheduleHide();
                  }),
                ),
              ),
            ),
            // 底部控制层
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 220),
                opacity: _showOverlay && !_locked ? 1 : 0,
                child: IgnorePointer(
                  ignoring: !_showOverlay || _locked,
                  child: Container(
                    padding: EdgeInsets.fromLTRB(14 + pad.left, 50, 14 + pad.right, 14 + pad.bottom),
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x00000000), Color(0xCC000000)],
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                widget.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(widget.sourceName, style: const TextStyle(color: Colors.white60, fontSize: 10)),
                          ],
                        ),
                        const SizedBox(height: 10),
                        SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3,
                            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                            overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
                            activeTrackColor: const Color(0xFF5FCBC1),
                            inactiveTrackColor: const Color(0x33FFFFFF),
                            thumbColor: const Color(0xFF5FCBC1),
                            overlayColor: const Color(0x335FCBC1),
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
                              if (mounted) setState(() { _seeking = false; });
                              _scheduleHide();
                            },
                          ),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Text(_fmt(v.position), style: const TextStyle(color: Colors.white70, fontSize: 10)),
                            const Spacer(),
                            IconButton(
                              onPressed: () async {
                                if (_playing) {
                                  await _controller.pause();
                                } else {
                                  await _controller.play();
                                }
                                _scheduleHide();
                              },
                              icon: Icon(_playing ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white, size: 28),
                            ),
                            IconButton(
                              onPressed: () async {
                                setState(() => _muted = !_muted);
                                await _controller.setMuted(_muted);
                                _scheduleHide();
                              },
                              icon: Icon(_muted ? Icons.volume_off_rounded : Icons.volume_up_rounded, color: Colors.white, size: 22),
                            ),
                            TextButton(
                              onPressed: () async {
                                const speeds = [1.0, 1.25, 1.5, 2.0];
                                final idx = speeds.indexOf(_speed);
                                final next = speeds[(idx + 1) % speeds.length];
                                setState(() => _speed = next);
                                await _controller.setPlaybackSpeed(next);
                                _scheduleHide();
                              },
                              child: Text('${_speed}x', style: const TextStyle(color: Colors.white, fontSize: 12)),
                            ),
                            if (widget.src == 'av')
                              IconButton(
                                onPressed: () {
                                  setState(() {
                                    _subtitlesOn = !_subtitlesOn;
                                    _cueText = _subtitlesOn
                                        ? subtitleTextAt(_cues, _controller.value.position.inMilliseconds / 1000.0)
                                        : null;
                                  });
                                  _scheduleHide();
                                },
                                icon: Icon(Icons.closed_caption_rounded,
                                    color: _subtitlesOn ? Colors.white : Colors.white38, size: 22),
                              ),
                            const Spacer(),
                            Text(_fmt(v.duration), style: const TextStyle(color: Colors.white70, fontSize: 10)),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(_isLandscape ? '横屏模式 · 下滑关闭已禁用，点左上角返回或旋转回竖屏' : '下滑返回，轻点显示或隐藏控制', style: const TextStyle(color: Colors.white38, fontSize: 10)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (_subtitlesOn && (_cueText ?? '').isNotEmpty)
              Positioned(
                left: 16 + pad.left,
                right: 16 + pad.right,
                bottom: _isLandscape ? 26 : 128,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(color: const Color(0xB3000000), borderRadius: BorderRadius.circular(8)),
                      child: Text(
                        _cueText ?? '',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white, fontSize: 15, height: 1.35, fontWeight: FontWeight.w500),
                      ),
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

  Widget _glassIcon(IconData icon, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(color: const Color(0x55000000), shape: BoxShape.circle, border: Border.all(color: const Color(0x22FFFFFF))),
        child: Icon(icon, color: Colors.white, size: 18),
      ),
    );
  }

  Widget _overlayTag(String text, Color bg, {bool big = false}) {
    return Container(
      constraints: big ? const BoxConstraints(minHeight: 44, minWidth: 44) : null,
      alignment: big ? Alignment.center : null,
      padding: EdgeInsets.symmetric(horizontal: big ? 12 : 8, vertical: big ? 8 : 5),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(big ? 12 : 9), border: Border.all(color: const Color(0x22FFFFFF))),
      child: Text(text, style: TextStyle(color: Colors.white, fontSize: big ? 12 : 10, fontWeight: FontWeight.w600, height: 1)),
    );
  }

  String _fmt(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }
}
