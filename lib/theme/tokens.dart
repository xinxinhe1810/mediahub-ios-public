import 'package:flutter/material.dart';

class AppColors {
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
  static const lg = 16.0;
  static const xl = 20.0;
  static const xxl = 24.0;
}

ThemeData buildAppTheme() {
  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.light,
    scaffoldBackgroundColor: AppColors.bg,
    colorScheme: ColorScheme.fromSeed(
      seedColor: AppColors.brand,
      primary: AppColors.brand,
      surface: AppColors.surface,
      brightness: Brightness.light,
    ),
    fontFamily: 'PingFang SC',
    splashFactory: InkSparkle.splashFactory,
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(
      bodyColor: AppColors.text,
      displayColor: AppColors.text,
    ),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: AppColors.brand)),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(backgroundColor: AppColors.brand, foregroundColor: Colors.white)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(foregroundColor: AppColors.brand, side: const BorderSide(color: AppColors.border))),
  );
}
