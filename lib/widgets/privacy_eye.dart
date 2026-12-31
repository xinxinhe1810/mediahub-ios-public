import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../state/privacy.dart';
import '../theme/tokens.dart';

/// 全局隐私蒙眼按钮：放在各页右上角，一点即糊，不用进设置。
class PrivacyEyeButton extends StatelessWidget {
  final bool dark;
  const PrivacyEyeButton({super.key, this.dark = false});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: Privacy.enabled,
      builder: (_, priv, __) {
        final fg = dark ? Colors.white : AppColors.text;
        final bg = dark ? const Color(0x66000000) : Colors.white.withValues(alpha: .86);
        final border = dark ? const Color(0x22FFFFFF) : const Color(0x14000000);
        return Tooltip(
          message: priv ? '关闭隐私蒙眼' : '开启隐私蒙眼',
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => Privacy.toggle(!priv),
            child: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(color: bg, shape: BoxShape.circle, border: Border.all(color: border)),
              child: Icon(
                priv ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                size: 19,
                color: priv ? (dark ? Colors.white : AppColors.brand) : fg,
              ),
            ),
          ),
        );
      },
    );
  }
}


/// 给任意图片/内容套一层“隐私蒙眼”模糊。
class PrivacyBlur extends StatelessWidget {
  final Widget child;
  final double sigma;
  const PrivacyBlur({super.key, required this.child, this.sigma = 14});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: Privacy.enabled,
      builder: (_, priv, __) => priv
          ? RepaintBoundary(
              child: ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: sigma > 12 ? 12 : sigma, sigmaY: sigma > 12 ? 12 : sigma),
                child: child,
              ),
            )
          : child,
    );
  }
}


/// 隐私模式下用静态封面替代实时视频，避免每帧视频都做高斯模糊。
class PrivacyVideo extends StatelessWidget {
  final Widget child;
  final Widget? fallback;
  final double sigma;
  const PrivacyVideo({super.key, required this.child, this.fallback, this.sigma = 12});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: Privacy.enabled,
      builder: (_, priv, __) {
        if (!priv) return child;
        final bg = fallback ?? Container(color: const Color(0xFF0A1412));
        return RepaintBoundary(
          child: ImageFiltered(
            imageFilter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
            child: bg,
          ),
        );
      },
    );
  }
}
