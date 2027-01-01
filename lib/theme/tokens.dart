import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 状态栏样式：浅色页面用深色图标（默认），全屏深色页用浅色图标。
class AppStatusBarStyle {
  static const dark = SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.dark,
    statusBarBrightness: Brightness.light,
  );
  static const light = SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    statusBarBrightness: Brightness.dark,
  );
}

/// 页面根级状态栏样式包装：浅色页面用 [light] = false（深色图标，默认），
/// 黑色全屏页（feed/图集查看器/播放器）用 [light] = true（浅色图标）。
/// 用 AnnotatedRegion 而不是全局 SystemChrome，避免切换页面后样式泄漏。
class AppStatusBar extends StatelessWidget {
  final bool light;
  final Widget child;
  const AppStatusBar({super.key, this.light = false, required this.child});

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: light ? AppStatusBarStyle.light : AppStatusBarStyle.dark,
      child: child,
    );
  }
}

/// 封面网格卡片高度：列宽 × 图比例 + 内容高度（标题/来源/元信息），代替 childAspectRatio，
/// 避免小屏或长标题时 RenderFlex 溢出。
double mediaGridMainAxisExtent(
  BuildContext context, {
  required int columns,
  required double imageAspect,
  required EdgeInsets padding,
  required double crossAxisSpacing,
  double contentHeight = 66,
}) {
  final totalWidth = MediaQuery.sizeOf(context).width - padding.left - padding.right;
  final cellWidth = ((totalWidth - crossAxisSpacing * (columns - 1)) / columns).clamp(1.0, double.infinity).toDouble();
  final scale = MediaQuery.textScalerOf(context).scale(1.0);
  return cellWidth / imageAspect + contentHeight * scale;
}

/// MediaHub v4.2 双主题状态（默认深空 #101114，可实时切换雾白 #FAFAFD）
class AppThemeMode {
  AppThemeMode._();
  static final ValueNotifier<ThemeMode> notifier = ValueNotifier<ThemeMode>(ThemeMode.light);
  static bool get isDark => notifier.value == ThemeMode.dark;
  static void toggle() {
    notifier.value = isDark ? ThemeMode.light : ThemeMode.dark;
  }
}

class AppColors {
  // 原版浅色基准（旧页面大量硬编码 Colors.white 卡片 + AppColors.text*，暗色 token 会让字看不见）
  static const brand = Color(0xFF0F7169);
  static const brand600 = Color(0xFF0B5B55);
  static const brand400 = Color(0xFF3DA79D);
  static const brand100 = Color(0xFFCDEDE9);
  static const brand50 = Color(0xFFEAF7F5);
  static const accent = Color(0xFFE8A04A);
  static const accentSoft = Color(0xFFFFF5E8);
  static const bg = Color(0xFFF5F7F6);
  static const surface = Colors.white;
  static const surface2 = Color(0xFFEDF2F0);
  static const border = Color(0xFFDDE5E2);
  static const text = Color(0xFF12201C);
  static const text2 = Color(0xFF556661);
  static const text3 = Color(0xFF5F716C);
  static const danger = Color(0xFFC2483F);
  static const success = Color(0xFF1F7A52);
  static const info = Color(0xFF4C7DF0);

  // 兼容别名（主题切换保留但默认浅色）
  static const lightBg = bg;
  static const lightSurface = surface;
  static const lightSurface2 = surface2;
  static const lightText = text;
  static const lightText2 = text2;
  static const lightAccent = brand;
  static const lightDanger = danger;
}

class AppRadius {
  static const sm = 12.0;
  static const md = 16.0;
  static const lg = 20.0;
  static const xl = 24.0;
  static const xxl = 28.0;
}

class AppSpacing {
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 18.0;
  static const xl = 20.0;
  static const xxl = 24.0;
}

ThemeData buildAppTheme({bool dark = true}) {
  final bg = dark ? AppColors.bg : AppColors.lightBg;
  final surface = dark ? AppColors.surface : AppColors.lightSurface;
  final primary = dark ? AppColors.accent : AppColors.lightAccent;
  final fg = dark ? AppColors.text : AppColors.lightText;
  final base = ThemeData(
    useMaterial3: true,
    brightness: dark ? Brightness.dark : Brightness.light,
    scaffoldBackgroundColor: bg,
    colorScheme: ColorScheme.fromSeed(
      seedColor: primary,
      primary: primary,
      surface: surface,
      brightness: dark ? Brightness.dark : Brightness.light,
    ),
    fontFamily: 'PingFang SC',
    splashFactory: InkSparkle.splashFactory,
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(bodyColor: fg, displayColor: fg),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: primary)),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: primary,
        foregroundColor: dark ? AppColors.bg : Colors.white,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: primary,
        side: BorderSide(color: dark ? AppColors.border : const Color(0x2214151B)),
      ),
    ),
  );
}
