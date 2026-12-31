import 'package:flutter/material.dart';

/// MediaHub v4.2 双主题状态（默认深空 #101114，可实时切换雾白 #FAFAFD）
class AppThemeMode {
  AppThemeMode._();
  static final ValueNotifier<ThemeMode> notifier = ValueNotifier<ThemeMode>(ThemeMode.dark);
  static bool get isDark => notifier.value != ThemeMode.light;
  static void toggle() {
    notifier.value = isDark ? ThemeMode.light : ThemeMode.dark;
  }
}

class AppColors {
  // v4.2 默认深空暗色基准，兼容现有静态引用
  static const brand = Color(0xFF68DCCA);
  static const brand600 = Color(0xFF4FC7B4);
  static const brand400 = Color(0xFF8CE8DB);
  static const brand100 = Color(0xFF193A39);
  static const brand50 = Color(0xFF152B2A);
  static const accent = Color(0xFF68DCCA);
  static const accentSoft = Color(0xFF193A39);
  static const bg = Color(0xFF101114);
  static const surface = Color(0xFF181A20);
  static const surface2 = Color(0xFF202126);
  static const border = Color(0x18FFFFFF);
  static const text = Color(0xFFF6F7FB);
  static const text2 = Color(0xFFA6A9B2);
  static const text3 = Color(0xFF7E828E);
  static const danger = Color(0xFFFF8D94);
  static const success = Color(0xFF68DCCA);
  static const info = Color(0xFFA0C9FF);

  // 雾白浅色 Token
  static const lightBg = Color(0xFFFAFAFD);
  static const lightSurface = Color(0xFFFFFFFF);
  static const lightSurface2 = Color(0xFFEEEEF4);
  static const lightText = Color(0xFF14151B);
  static const lightText2 = Color(0xFF666975);
  static const lightAccent = Color(0xFF145BC0);
  static const lightDanger = Color(0xFFBC293F);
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
