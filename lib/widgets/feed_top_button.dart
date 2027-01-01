import 'package:flutter/material.dart';

import '../theme/tokens.dart';

/// 全站/单源推荐顶栏统一的圆形按钮（搜索 / 眼睛 / 标签），固定 44×44 触控区。
class FeedTopButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final String? tooltip;
  final bool dark;
  final double size;
  final Color? iconColor;

  const FeedTopButton({
    super.key,
    required this.icon,
    this.onTap,
    this.tooltip,
    this.dark = false,
    this.size = 44,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    final fg = iconColor ?? (dark ? Colors.white : AppColors.text);
    final bg = dark ? const Color(0x66000000) : Colors.white.withValues(alpha: .86);
    final border = dark ? const Color(0x22FFFFFF) : const Color(0x14000000);
    final btn = InkWell(
      customBorder: const CircleBorder(),
      onTap: onTap,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: bg, shape: BoxShape.circle, border: Border.all(color: border)),
        child: Icon(icon, size: 19, color: fg),
      ),
    );
    return tooltip != null ? Tooltip(message: tooltip!, child: btn) : btn;
  }
}
