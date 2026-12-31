import 'package:flutter/cupertino.dart';

/// MediaHub v4.2: 全站所有取消喜欢（含由喜欢切换为不喜欢）统一二次确认。
/// 默认保留喜欢；确认后仅撤销喜欢关系，保留已保存到 NAS 的文件与播放进度。
Future<bool> confirmUnlike(BuildContext context, {String title = ''}) async {
  final label = title.trim().isEmpty ? '这条内容' : '《${title.trim()}》';
  final res = await showCupertinoDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => CupertinoAlertDialog(
      title: Text('取消喜欢$label？'),
      content: const Padding(
        padding: EdgeInsets.only(top: 6),
        child: Text('仅撤销喜欢关系，已保存到 NAS 的文件、正文与播放进度会继续保留。'),
      ),
      actions: [
        CupertinoDialogAction(
          isDefaultAction: true,
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('保留喜欢'),
        ),
        CupertinoDialogAction(
          isDestructiveAction: true,
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('取消喜欢'),
        ),
      ],
    ),
  );
  return res == true;
}
