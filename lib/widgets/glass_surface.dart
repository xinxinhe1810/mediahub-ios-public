import 'dart:ui';

import 'package:flutter/material.dart';

/// MediaHub v4.2 苹果式毛玻璃基础组件（22pt 模糊，30–36pt 轻视觉 + 44×44 独立触控区）。
class GlassContainer extends StatelessWidget {
  final Widget child;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final double blur;
  final Color? color;
  final Color? borderColor;

  const GlassContainer({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(18)),
    this.padding,
    this.blur = 22,
    this.color,
    this.borderColor,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fill = color ?? (dark ? const Color(0xB8181A20) : const Color(0xCCFFFFFF));
    final stroke = borderColor ?? (dark ? const Color(0x22FFFFFF) : const Color(0x1614151B));
    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: fill,
            borderRadius: borderRadius,
            border: Border.all(color: stroke),
          ),
          child: child,
        ),
      ),
    );
  }
}

class GlassCircleButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;
  final Color? iconColor;
  final double visualSize;

  const GlassCircleButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.tooltip,
    this.iconColor,
    this.visualSize = 34,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final btn = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: 44,
        height: 44,
        child: Center(
          child: GlassContainer(
            borderRadius: BorderRadius.circular(999),
            child: SizedBox(
              width: visualSize,
              height: visualSize,
              child: Icon(icon, size: 19, color: iconColor ?? (dark ? Colors.white : const Color(0xFF14151B))),
            ),
          ),
        ),
      ),
    );
    return tooltip != null ? Tooltip(message: tooltip!, child: btn) : btn;
  }
}
