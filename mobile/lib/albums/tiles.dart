import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/image_store.dart';
import '../common/theme.dart';
import '../common/thumbhash.dart';
import '../native/bridge.dart';
import '../state.dart';

class MemoryThumbnail extends StatelessWidget {
  const MemoryThumbnail(this.bytes, {super.key});

  final Uint8List bytes;

  @override
  Widget build(BuildContext context) => Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true);
}

/// 备份状态角标：已在服务端 实心云、等待上传 上传云、上传中 进度环、失败 !、服务端已删除 ⊘；没备份的没有角标
class StateBadge extends ConsumerWidget {
  const StateBadge(this.item, {super.key});

  final GridItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    switch (item.state) {
      case ItemBackupState.done:
        return const Shadowed(CupertinoIcons.cloud_fill, size: 15);
      case ItemBackupState.notSelected:
        return const SizedBox.shrink();
      case ItemBackupState.queued:
        return const Shadowed(CupertinoIcons.cloud_upload, size: 17);
      case ItemBackupState.inFlight:
        final progress = ref.watch(uploadProgressProvider.select((p) => p[item.id]));
        return Container(
          width: 20,
          height: 20,
          padding: const EdgeInsets.all(3),
          decoration: const BoxDecoration(color: Color(0x80000000), shape: BoxShape.circle),
          child: progress == null
              ? const CupertinoActivityIndicator(radius: 6, color: CupertinoColors.white)
              : CustomPaint(painter: RingPainter(progress)),
        );
      case ItemBackupState.failed:
        return Container(
          decoration: const BoxDecoration(color: CupertinoColors.white, shape: BoxShape.circle),
          child: const Icon(CupertinoIcons.exclamationmark_circle_fill, size: 18, color: CupertinoColors.systemRed),
        );
      case ItemBackupState.skipped:
        return const Shadowed(CupertinoIcons.slash_circle, size: 17);
    }
  }
}

class RingPainter extends CustomPainter {
  RingPainter(this.value);

  final double value;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(1);
    final paint = Paint()
      ..color = const Color(0x55FFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawArc(rect, 0, 6.2832, false, paint);
    canvas.drawArc(rect, -1.5708, 6.2832 * value.clamp(0.03, 1.0), false, paint..color = CupertinoColors.white);
  }

  @override
  bool shouldRepaint(RingPainter old) => old.value != value;
}

/// 白色图标加阴影，在任何照片上都看得清
class Shadowed extends StatelessWidget {
  const Shadowed(this.icon, {super.key, required this.size});

  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) => Icon(
    icon,
    size: size,
    color: CupertinoColors.white,
    shadows: const [Shadow(color: Color(0x99000000), blurRadius: 3)],
  );
}

class SelectionMark extends StatelessWidget {
  const SelectionMark({super.key, required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? context.tint : const Color(0x33000000),
        border: Border.all(color: CupertinoColors.white, width: 1.5),
      ),
      child: selected ? const Icon(CupertinoIcons.checkmark, size: 13, color: CupertinoColors.white) : null,
    );
  }
}

/// 本机照片的缩略图（读取中显示灰色占位）
class LocalThumbnail extends ConsumerWidget {
  const LocalThumbnail(this.localIdentifier, {super.key});

  final String localIdentifier;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bytes = ref.watch(thumbnailProvider(localIdentifier)).value;
    if (bytes == null) return ColoredBox(color: context.resolve(CupertinoColors.systemGrey5));
    return MemoryThumbnail(bytes);
  }
}

/// 云端照片的缩略图：本机有这张时用本机的，否则用服务端的（磁盘缓存，以资产 id 为键）；
/// 下载完成前显示 ThumbHash 模糊图，没有 ThumbHash 时是灰色
class CloudThumbnail extends ConsumerWidget {
  const CloudThumbnail({super.key, this.assetId, this.localIdentifier, this.url, this.thumbhash});

  final String? assetId;
  final String? localIdentifier;
  final String? url;
  final String? thumbhash;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (localIdentifier case final local?) return LocalThumbnail(local);
    final Widget placeholder = thumbhash == null
        ? ColoredBox(color: context.resolve(CupertinoColors.systemGrey5))
        : Image(image: ThumbHashImage(thumbhash!), fit: BoxFit.cover, gaplessPlayback: true);
    final full = resolveServerUrl(ref, url);
    final id = assetId;
    if (full == null || id == null) return placeholder;
    return Image(
      image: CloudImage(ref.watch(imageStoreProvider), id, ImageKind.thumb, full),
      fit: BoxFit.cover,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => placeholder,
      frameBuilder: (_, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded) return child;
        return Stack(
          fit: StackFit.expand,
          children: [
            placeholder,
            AnimatedOpacity(opacity: frame == null ? 0 : 1, duration: const Duration(milliseconds: 200), child: child),
          ],
        );
      },
    );
  }
}

/// 网格上的角标：左下视频时长或 LIVE，右下收藏
class AssetBadges extends StatelessWidget {
  const AssetBadges(this.asset, {super.key});

  final CloudAsset asset;

  @override
  Widget build(BuildContext context) {
    final video = asset.mediaType == 'video';
    final live = isLivePhoto(asset);
    return Stack(
      fit: StackFit.expand,
      children: [
        if (video || live)
          Positioned(
            left: 5,
            bottom: 4,
            child: video
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Shadowed(CupertinoIcons.videocam_fill, size: 15),
                      if (asset.durationMs case final ms?) ...[
                        const SizedBox(width: 3),
                        ShadowedText(formatDuration(ms)),
                      ],
                    ],
                  )
                : const Shadowed(CupertinoIcons.circle_grid_hex, size: 14),
          ),
        if (asset.isFavorite)
          const Positioned(right: 5, bottom: 4, child: Shadowed(CupertinoIcons.heart_fill, size: 14)),
      ],
    );
  }
}

/// 白色小字加阴影（网格上的视频时长）
class ShadowedText extends StatelessWidget {
  const ShadowedText(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: const TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w600,
      color: CupertinoColors.white,
      shadows: [Shadow(color: Color(0x99000000), blurRadius: 3)],
    ),
  );
}

bool isLivePhoto(CloudAsset asset) => asset.mediaType == 'live_photo' || asset.subtypes.contains('live');

/// 视频时长：0:07、12:30、1:02:03
String formatDuration(int ms) {
  final total = (ms / 1000).round();
  final h = total ~/ 3600, m = total % 3600 ~/ 60, s = total % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
}
