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
          ? ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma), child: child)
          : child,
    );
  }
}
