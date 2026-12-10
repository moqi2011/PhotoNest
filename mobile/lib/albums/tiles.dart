import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/theme.dart';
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

/// 云端照片的缩略图：本机有这张时用本机的，否则用服务端的签名 URL
class CloudThumbnail extends ConsumerWidget {
  const CloudThumbnail({super.key, this.localIdentifier, this.url});

  final String? localIdentifier;
  final String? url;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (localIdentifier case final local?) return LocalThumbnail(local);
    final placeholder = ColoredBox(color: context.resolve(CupertinoColors.systemGrey5));
    final full = resolveServerUrl(ref, url);
    if (full == null) return placeholder;
    return Image.network(
      full,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => placeholder,
      frameBuilder: (_, child, frame, _) => frame == null ? placeholder : child,
    );
  }
}
