import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../theme/tokens.dart';

/// 统一图片占位：加载中显示浅底 + 小 loading，加载失败显示浅底 + 破图图标。
/// 图集网格/图片卡片加载与失败都不留白。
class ImgPlaceholder extends StatelessWidget {
  final bool failed;
  final double iconSize;
  final double spinnerRadius;

  const ImgPlaceholder.loading({super.key, this.iconSize = 22, this.spinnerRadius = 9})
      : failed = false;

  const ImgPlaceholder.failed({super.key, this.iconSize = 22, this.spinnerRadius = 9})
      : failed = true;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFFE9F1EE),
      alignment: Alignment.center,
      child: failed
          ? Icon(Icons.image_not_supported_outlined, size: iconSize, color: AppColors.text3)
          : SizedBox(
              width: spinnerRadius * 2,
              height: spinnerRadius * 2,
              child: CupertinoActivityIndicator(radius: spinnerRadius, color: AppColors.brand),
            ),
    );
  }
}
