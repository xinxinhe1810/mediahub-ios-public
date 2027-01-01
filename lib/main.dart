import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api/mediahub_api.dart';
import 'player/local_hls_proxy.dart';
import 'screens/home_shell.dart';
import 'services/network_probe.dart';
import 'services/playback_settings.dart';
import 'services/ui_layout.dart';
import 'state/privacy.dart';
import 'state/server_config.dart';
import 'theme/tokens.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 图片缓存上限（默认 100MB 偏小，3:4 卡片墙容易反复解码）
  PaintingBinding.instance.imageCache.maximumSizeBytes = 220 << 20;
  PaintingBinding.instance.imageCache.maximumSize = 300;
  // 两个 prefs 并行读取；MediaKit 延迟到首次播放前初始化
  await Future.wait([ServerConfig.load(), Privacy.load(), PlaybackSettings.load(), MediaHubPlayInfoApi.ensureLoaded(), UiLayout.load()]);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    statusBarBrightness: Brightness.dark,
  ));
  runApp(const MediaHubApp());
  // 首帧后再预建本地代理与缓存索引，不阻塞冷启动
  WidgetsBinding.instance.addPostFrameCallback((_) {
    LocalHlsProxy.instance.prestart();
    // 启动网络探测（LAN / Tailscale / IPv6 / 公网）→ 给 RouteRanker 提供新鲜排序依据
    NetworkProbe.run();
    // 服务端界面布局（列数/卡片字段开关）：先缓存后拉取，失败静默
    unawaited(UiLayout.refresh(force: true));
  });
}

class MediaHubApp extends StatelessWidget {
  const MediaHubApp({super.key});

  @override
  Widget build(BuildContext context) {
    return Builder(
      builder: (_) {
        const dark = false; // 旧页面硬编码浅色卡片，强制浅色主题保证对比度
        return MaterialApp(
          title: 'MediaHub',
          debugShowCheckedModeBanner: false,
          themeMode: ThemeMode.light,
          theme: buildAppTheme(dark: false),
          darkTheme: buildAppTheme(dark: false),
          home: const HomeShell(),
          builder: (context, child) {
            return CupertinoTheme(
              data: CupertinoThemeData(
                brightness: dark ? Brightness.dark : Brightness.light,
                primaryColor: dark ? AppColors.accent : AppColors.lightAccent,
                scaffoldBackgroundColor: dark ? AppColors.bg : AppColors.lightBg,
                barBackgroundColor: dark ? AppColors.bg : AppColors.lightBg,
              ),
              child: child ?? const SizedBox.shrink(),
            );
          },
        );
      },
    );
  }
}
