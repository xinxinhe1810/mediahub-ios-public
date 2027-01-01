import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../state/privacy.dart';
import '../theme/tokens.dart';
import 'feed_top_button.dart';

/// 全局隐私蒙眼按钮：放在各页右上角，一点即糊，不用进设置。
/// 与顶栏搜索按钮共用 [FeedTopButton]（同一组件同一尺寸 44）。
class PrivacyEyeButton extends StatelessWidget {
  final bool dark;
  final Key? buttonKey;
  const PrivacyEyeButton({super.key, this.dark = false, this.buttonKey});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: Privacy.enabled,
      builder: (_, priv, __) {
        return FeedTopButton(
          key: buttonKey,
          icon: priv ? Icons.visibility_off_outlined : Icons.visibility_outlined,
          tooltip: priv ? '关闭隐私蒙眼' : '开启隐私蒙眼',
          dark: dark,
          iconColor: priv ? (dark ? Colors.white : AppColors.brand) : null,
          onTap: () => Privacy.toggle(!priv),
        );
      },
    );
  }
}


/// 给任意图片/内容套一层“隐私蒙眼”模糊。
class PrivacyBlur extends StatelessWidget {
  final Widget child;
  final double sigma;
  const PrivacyBlur({super.key, required this.child, this.sigma = 8});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: Privacy.enabled,
      builder: (_, priv, __) => priv
          ? RepaintBoundary(
              child: ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: sigma > 10 ? 10 : sigma, sigmaY: sigma > 10 ? 10 : sigma),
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
  const PrivacyVideo({super.key, required this.child, this.fallback, this.sigma = 10});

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
