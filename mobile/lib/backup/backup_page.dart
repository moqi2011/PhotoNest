import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/group.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';
import 'album_picker.dart';
import 'details_page.dart';
import 'format.dart';
import 'notices.dart';

/// 备份页：先在上方选一个云端相册（或照片库），网格中每张照片的勾表示它在不在这个相册。
/// 点一下勾上：在后台上传并加入相册（已在服务端的直接加入）；再点一下取消：已加入的从相册移除，还没传的取消。
/// 右下角是备份状态，长按一张看详情。上方一行简短状态，点开是备份详情。
class BackupPage extends ConsumerWidget {
  const BackupPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final snapshot = ref.watch(snapshotProvider);
    final authorization = ref.watch(authorizationProvider).value;
    final first = ref.watch(gridPageProvider(0));
    final total = first.value?.total ?? 0;
    final album = ref.watch(settingsProvider.select((s) => s.value?.currentAlbumId));
    return CupertinoPageScaffold(
      child: CustomScrollView(
        slivers: [
          const CupertinoSliverNavigationBar(largeTitle: Text('备份')),
          if (snapshot.value case final s?)
            SliverToBoxAdapter(
              child: Column(
                children: [
                  ...backupNotices(context, ref, s, authorization),
                  _AlbumBar(album: album),
                  _StatusLine(snapshot: s),
                ],
              ),
            ),
          if (first.hasValue && total == 0)
            SliverFillRemaining(hasScrollBody: false, child: _emptyState(snapshot.value, authorization))
          else
            SliverPadding(
              padding: const EdgeInsets.only(top: 4, bottom: 8),
              sliver: SliverGrid.builder(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 100,
                  mainAxisSpacing: 2,
                  crossAxisSpacing: 2,
                ),
                itemCount: total,
                itemBuilder: (context, index) => _GridCell(index: index, album: album),
              ),
            ),
        ],
      ),
    );
  }

  Widget _emptyState(BackupSnapshot? s, PhotoAuthorization? authorization) {
    final allowed = authorization == PhotoAuthorization.authorized || authorization == PhotoAuthorization.limited;
    if (!allowed) {
      return const EmptyState(
        icon: CupertinoIcons.photo_on_rectangle,
        title: '还没有照片',
        message: '允许访问相册后，这里显示要备份的照片与视频。',
      );
    }
    if (s?.isRunning ?? false) return const EmptyState(icon: CupertinoIcons.photo_on_rectangle, title: '正在扫描相册…');
    return const EmptyState(
      icon: CupertinoIcons.photo_on_rectangle,
      title: '还没有扫描相册',
      message: '点上方的“开始”扫描相册，这里显示本机的照片与视频。',
    );
  }
}

/// 选择目标相册并保存到设置；返回选中的 ID（"" 是照片库），取消时 null
Future<String?> chooseAlbum(BuildContext context, WidgetRef ref) async {
  final current = ref.read(settingsProvider).value?.currentAlbumId;
  final choice = await pickAlbum(context, current: current);
  if (choice == null) return null;
  final id = choice.album?.id ?? '';
  await ref.read(settingsProvider.notifier).change((s) => s.currentAlbumId = id);
  return id;
}

/// 当前的目标相册，点开切换
class _AlbumBar extends ConsumerWidget {
  const _AlbumBar({required this.album});

  /// null：还没选；""：照片库
  final String? album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albums = ref.watch(cloudAlbumsProvider).value;
    final CloudAlbum? info = albums?.where((a) => a.id == album).firstOrNull;
    final String title;
    final String? detail;
    switch (album) {
      case null:
        (title, detail) = ('选择要备份到的相册', null);
      case '':
        (title, detail) = ('照片库', '只备份，不加入相册');
      default:
        if (albums != null && info == null) {
          (title, detail) = ('相册已不存在', '请重新选择');
        } else {
          (title, detail) = (info?.title ?? '…', info == null ? null : '${info.assetCount} 项');
        }
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => chooseAlbum(context, ref),
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 4, 16, 2),
        padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
        decoration: BoxDecoration(color: context.groupedCard, borderRadius: BorderRadius.circular(10)),
        child: Row(
          children: [
            Icon(
              album == '' ? CupertinoIcons.photo_on_rectangle : CupertinoIcons.rectangle_stack,
              color: context.tint,
              size: 22,
            ),
            const SizedBox(width: 10),
            Text('备份到', style: TextStyle(fontSize: 15, color: context.secondaryLabel)),
            const SizedBox(width: 8),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: title,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: album == null ? context.tint : context.label,
                      ),
                    ),
                    if (detail != null)
                      TextSpan(
                        text: '  $detail',
                        style: TextStyle(fontSize: 13, color: context.secondaryLabel),
                      ),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 15),
              ),
            ),
            Icon(CupertinoIcons.chevron_down, size: 14, color: context.tertiaryLabel),
          ],
        ),
      ),
    );
  }
}

/// 网格上方的一行状态：在做什么、剩余多少；正在备份时可以停止。点开是详情。
class _StatusLine extends ConsumerWidget {
  const _StatusLine({required this.snapshot});

  final BackupSnapshot snapshot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = snapshot;
    final c = s.counts;
    final allDone = c.total > 0 && c.pending + c.inFlight + c.failed == 0;
    final details = statusDetails(c);
    final backup = ref.read(nativeProvider).backup;
    final allowed = switch (ref.watch(authorizationProvider).value) {
      PhotoAuthorization.authorized || PhotoAuthorization.limited => true,
      _ => false,
    };
    final IconData icon;
    final Color color;
    if (allDone && (c.selected > 0 || c.notSelected == 0)) {
      (icon, color) = (CupertinoIcons.checkmark_alt_circle_fill, context.resolve(CupertinoColors.systemGreen));
    } else if (c.failed > 0) {
      (icon, color) = (CupertinoIcons.exclamationmark_circle_fill, context.destructive);
    } else {
      (icon, color) = (CupertinoIcons.cloud_upload, context.secondaryLabel);
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => openDetails(context),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 6),
        child: SizedBox(
          height: 32,
          child: Row(
            children: [
              SizedBox(
                width: 22,
                child: s.isRunning ? const CupertinoActivityIndicator(radius: 8) : Icon(icon, size: 20, color: color),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: phaseText(s),
                        style: TextStyle(color: context.label),
                      ),
                      if (details.isNotEmpty) TextSpan(text: '  $details'),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, color: context.secondaryLabel),
                ),
              ),
              if (s.isRunning)
                _SmallButton('停止', backup.stop)
              else if (allowed && !allDone)
                _SmallButton('开始', backup.start),
              Icon(CupertinoIcons.chevron_forward, size: 14, color: context.tertiaryLabel),
            ],
          ),
        ),
      ),
    );
  }
}

class _SmallButton extends StatelessWidget {
  const _SmallButton(this.text, this.onPressed);

  final String text;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => CupertinoButton(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    minimumSize: const Size(0, 32),
    onPressed: onPressed,
    child: Text(text, style: const TextStyle(fontSize: 15)),
  );
}

/// 网格的一格：缩略图、右上角是否在当前相册的勾、右下角备份状态。点一下勾选 / 取消，长按看详情
class _GridCell extends ConsumerWidget {
  const _GridCell({required this.index, required this.album});

  final int index;
  final String? album;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final page = ref.watch(gridPageProvider(index ~/ gridPageSize)).value;
    final offset = index % gridPageSize;
    final item = page != null && offset < page.items.length ? page.items[offset] : null;
    final placeholder = ColoredBox(color: context.resolve(CupertinoColors.systemGrey5));
    if (item == null) return placeholder;
    final bytes = ref.watch(thumbnailProvider(item.id)).value;
    final album = this.album;
    final members = album == null || album.isEmpty
        ? const <String>{}
        : ref.watch(albumMembersProvider(album)).value ?? const <String>{};
    final checked = album != null && isChecked(item, album, members);
    return GestureDetector(
      onTap: () => _toggle(context, ref, item),
      onLongPress: () => _showItem(context, ref, item),
      child: Stack(
        key: ValueKey(item.id),
        fit: StackFit.expand,
        children: [
          if (bytes == null) placeholder else _Thumbnail(bytes),
          if (checked) const ColoredBox(color: Color(0x33FFFFFF)),
          if (item.mediaType == 'video')
            const Positioned(left: 5, bottom: 4, child: _Shadowed(CupertinoIcons.videocam_fill, size: 16)),
          Positioned(right: 4, bottom: 4, child: _StateBadge(item)),
          if (album != null) Positioned(right: 5, top: 5, child: _SelectionMark(selected: checked)),
        ],
      ),
    );
  }

  /// 勾上：备份并加入相册；取消：还没加入的不再加入（没传的取消上传），已加入的从相册移除
  Future<void> _toggle(BuildContext context, WidgetRef ref, GridItem item) async {
    final native = ref.read(nativeProvider);
    final album = this.album ?? await chooseAlbum(context, ref);
    if (album == null || !context.mounted) return;
    if (item.state == ItemBackupState.skipped) {
      showToast(context, '服务器上已彻底删除，不再备份', icon: CupertinoIcons.slash_circle);
      return;
    }
    final members = album.isEmpty ? const <String>{} : await ref.read(albumMembersProvider(album).future);
    final membersNotifier = album.isEmpty ? null : ref.read(albumMembersProvider(album).notifier);
    if (!isChecked(item, album, members)) {
      await native.backup.backUp([item.id], album.isEmpty ? null : album);
      if (item.serverAssetId != null) membersNotifier?.add([item.serverAssetId!]);
    } else if (album.isEmpty) {
      if (item.state == ItemBackupState.done || item.state == ItemBackupState.inFlight) {
        if (context.mounted) {
          showToast(context, item.state == ItemBackupState.done ? '已在服务器上' : '正在上传', icon: CupertinoIcons.cloud);
        }
        return;
      }
      await native.backup.cancel([item.id], null);
    } else if (item.pendingAlbumIds.contains(album)) {
      await native.backup.cancel([item.id], album);
    } else {
      await native.backup.removeFromAlbum([item.id], album);
      if (item.serverAssetId != null) membersNotifier?.remove([item.serverAssetId!]);
    }
    // 待加入 / 已加入的相册变了而各状态数量不一定变，主动刷新
    ref.invalidate(gridPageProvider);
    ref.invalidate(cloudAlbumsProvider);
  }

  /// 长按：状态、失败原因、拍摄时间；失败的可以立即重试
  Future<void> _showItem(BuildContext context, WidgetRef ref, GridItem item) async {
    final lines = [
      itemStateText(item.state),
      if (item.error != null) item.error!,
      if (item.createdAtMs != null) '拍摄于 ${formatTime(item.createdAtMs!)}',
    ];
    final retry = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        message: Text(lines.join('\n')),
        actions: [
          if (item.state == ItemBackupState.failed)
            CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, true), child: const Text('立即重试')),
        ],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context), child: const Text('好')),
      ),
    );
    if (retry == true) {
      await ref.read(nativeProvider).backup.backUp([item.id], null);
      ref.invalidate(gridPageProvider);
    }
  }
}

class _Thumbnail extends StatelessWidget {
  const _Thumbnail(this.bytes);

  final Uint8List bytes;

  @override
  Widget build(BuildContext context) => Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true);
}

/// 备份状态角标：已在服务端 实心云、等待上传 上传云、上传中 进度环、失败 !、服务端已删除 ⊘；没备份的没有角标
class _StateBadge extends ConsumerWidget {
  const _StateBadge(this.item);

  final GridItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    switch (item.state) {
      case ItemBackupState.done:
        return const _Shadowed(CupertinoIcons.cloud_fill, size: 15);
      case ItemBackupState.notSelected:
        return const SizedBox.shrink();
      case ItemBackupState.queued:
        return const _Shadowed(CupertinoIcons.cloud_upload, size: 17);
      case ItemBackupState.inFlight:
        final progress = ref.watch(uploadProgressProvider.select((p) => p[item.id]));
        return Container(
          width: 20,
          height: 20,
          padding: const EdgeInsets.all(3),
          decoration: const BoxDecoration(color: Color(0x80000000), shape: BoxShape.circle),
          child: progress == null
              ? const CupertinoActivityIndicator(radius: 6, color: CupertinoColors.white)
              : CustomPaint(painter: _RingPainter(progress)),
        );
      case ItemBackupState.failed:
        return Container(
          decoration: const BoxDecoration(color: CupertinoColors.white, shape: BoxShape.circle),
          child: const Icon(CupertinoIcons.exclamationmark_circle_fill, size: 18, color: CupertinoColors.systemRed),
        );
      case ItemBackupState.skipped:
        return const _Shadowed(CupertinoIcons.slash_circle, size: 17);
    }
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.value);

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
  bool shouldRepaint(_RingPainter old) => old.value != value;
}

/// 白色图标加阴影，在任何照片上都看得清
class _Shadowed extends StatelessWidget {
  const _Shadowed(this.icon, {required this.size});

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

class _SelectionMark extends StatelessWidget {
  const _SelectionMark({required this.selected});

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
