import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'player/local_hls_proxy.dart';
import 'screens/home_shell.dart';
import 'state/privacy.dart';
import 'state/server_config.dart';
import 'theme/tokens.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 图片缓存上限（默认 100MB 偏小，3:4 卡片墙容易反复解码）
  PaintingBinding.instance.imageCache.maximumSizeBytes = 220 << 20;
  PaintingBinding.instance.imageCache.maximumSize = 300;
  // 两个 prefs 并行读取；MediaKit 延迟到首次播放前初始化
  await Future.wait([ServerConfig.load(), Privacy.load()]);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.dark,
    statusBarBrightness: Brightness.light,
  ));
  runApp(const MediaHubApp());
  // 首帧后再预建本地代理与缓存索引，不阻塞冷启动
  WidgetsBinding.instance.addPostFrameCallback((_) {
    LocalHlsProxy.instance.prestart();
  });
}

class MediaHubApp extends StatelessWidget {
  const MediaHubApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MediaHub',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: const HomeShell(),
      builder: (context, child) {
        return CupertinoTheme(
          data: const CupertinoThemeData(
            primaryColor: AppColors.brand,
            scaffoldBackgroundColor: AppColors.bg,
            barBackgroundColor: AppColors.bg,
          ),
          child: child ?? const SizedBox.shrink(),
        );
      },
    );
  }
}
