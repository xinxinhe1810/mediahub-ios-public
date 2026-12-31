import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../navigation/transitions.dart';
import '../state/privacy.dart';
import '../theme/tokens.dart';
import '../widgets/privacy_eye.dart';
import 'image_viewer_page.dart';

/// 图集缩略图网格：先看缩略图，再点开大图；下拉/滚动时懒加载，不会空白一片。
class ImageGridPage extends StatefulWidget {
  final List<String> images;
  final String title;
  const ImageGridPage({super.key, required this.images, this.title = ''});

  @override
  State<ImageGridPage> createState() => _ImageGridPageState();
}

class _ImageGridPageState extends State<ImageGridPage> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        surfaceTintColor: Colors.transparent,
        title: Text('${widget.title} · ${widget.images.length} 张', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        actions: const [PrivacyEyeButton(), SizedBox(width: 6)],
      ),
      body: GridView.builder(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 28),
        itemCount: widget.images.length,
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, mainAxisSpacing: 6, crossAxisSpacing: 6, childAspectRatio: 3 / 4),
        itemBuilder: (_, i) {
          final u = widget.images[i];
          final thumb = MediaHubApi.proxyImageUrl(MediaHubApi.thumbUrl(u, w: 400));
          final img = Image.network(
            thumb,
            fit: BoxFit.cover,
            cacheWidth: 360,
            loadingBuilder: (_, child, progress) {
              if (progress == null) return child;
              return Container(color: const Color(0xFFE3EBE8), alignment: Alignment.center, child: const CupertinoActivityIndicator(radius: 9));
            },
            errorBuilder: (_, __, ___) => Container(color: const Color(0xFFE3EBE8), alignment: Alignment.center, child: const Icon(Icons.broken_image_outlined, color: AppColors.text3, size: 20)),
          );
          return GestureDetector(
            onTap: () => Navigator.of(context).push(imageViewerRoute(
              ImageViewerPage(images: widget.images, initialIndex: i, title: widget.title),
            )),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: ValueListenableBuilder<bool>(
                valueListenable: Privacy.enabled,
                builder: (_, priv, __) => priv ? PrivacyBlur(child: img) : img,
              ),
            ),
          );
        },
      ),
    );
  }
}
