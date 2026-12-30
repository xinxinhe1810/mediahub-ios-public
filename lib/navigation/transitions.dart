import 'package:flutter/material.dart';

/// 当前页感觉的打开方式：淡入 + 轻微缩放，不是右滑新开一页。
Route<T> fadeScaleRoute<T>(Widget page, {bool opaque = true}) {
  return PageRouteBuilder<T>(
    pageBuilder: (_, __, ___) => page,
    transitionDuration: const Duration(milliseconds: 240),
    reverseTransitionDuration: const Duration(milliseconds: 200),
    opaque: opaque,
    barrierColor: Colors.transparent,
    transitionsBuilder: (_, anim, __, child) {
      final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.965, end: 1).animate(curved),
          child: child,
        ),
      );
    },
  );
}

Route<T> imageViewerRoute<T>(Widget page) => fadeScaleRoute<T>(page, opaque: false);
