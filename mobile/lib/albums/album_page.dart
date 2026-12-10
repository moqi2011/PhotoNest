import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backup/format.dart';
import '../common/group.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';
import 'add_photos_sheet.dart';
import '../common/timeline_grid.dart';
import 'tiles.dart';

/// 一个云端相册：与图库相同的时间线（新拍的在最下面），最下面是正要加入、还没传完的本机照片（带上传状态）。
/// 右上角 ＋ 从底部上拉选择本机照片添加；点一张可以移出相册（还没传完的可以取消）。
class AlbumPage extends ConsumerWidget {
  const AlbumPage({super.key, required this.albumId, required this.title});

  final String albumId;
  final String title;

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final added = await showAddPhotos(context, albumId: albumId, title: title);
    if (added == null || !context.mounted) return;
    showToast(context, '已添加 $added 项，在后台上传', icon: CupertinoIcons.cloud_upload);
    // 已在服务端的很快就加入了
    await ref.read(albumAssetsProvider(albumId).notifier).refreshHead();
    ref.invalidate(cloudAlbumsProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final assets = ref.watch(albumAssetsProvider(albumId));
    final pending = ref.watch(albumPendingProvider(albumId)).value ?? const <GridItem>[];
    final albumCount = ref.watch(
      cloudAlbumsProvider.select((a) => a.value?.where((x) => x.id == albumId).firstOrNull?.assetCount),
    );
    // 有照片传完、加入了相册：重新读取相册
    ref.listen(albumPendingProvider(albumId), (previous, next) {
      final before = previous?.value?.length ?? 0;
      if ((next.value?.length ?? 0) < before) {
        ref.read(albumAssetsProvider(albumId).notifier).refreshHead();
        ref.invalidate(cloudAlbumsProvider);
        ref.invalidate(albumMembersProvider(albumId));
      }
    });
    final state = assets.value;
    final items = state?.items ?? const <CloudAsset>[];
    // 已加入相册的不再显示为“正在加入”
    final shown = {for (final a in items) a.id};
    final uploading = pending.where((p) => p.serverAssetId == null || !shown.contains(p.serverAssetId)).toList();
    // 还有没加载的页时，总数以相册的数量为准
    final count = state?.nextCursor == null ? items.length : (albumCount ?? 0).clamp(items.length, 1 << 30);
    final back = CupertinoNavigationBarBackButton(onPressed: () => Navigator.maybePop(context));
    final add = CupertinoButton(
      key: const ValueKey('add-photos'),
      onPressed: () => _add(context, ref),
      child: const Icon(CupertinoIcons.add),
    );
    Widget message(Widget child) => TimelineGrid(
      count: 0,
      assetAt: (_) => null,
      onNeed: (_) {},
      dateAt: (_) => null,
      subtitle: title,
      onTap: (_, _) {},
      leading: back,
      trailing: add,
      empty: child,
    );
    return CupertinoPageScaffold(
      child: switch (state) {
        null when assets.hasError => message(
          EmptyState(icon: CupertinoIcons.exclamationmark_triangle, title: '读取相册失败', message: errorText(assets.error!)),
        ),
        null => message(const Center(child: CupertinoActivityIndicator())),
        _ when count == 0 && uploading.isEmpty => message(
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const EmptyState(icon: CupertinoIcons.photo_on_rectangle, title: '相册是空的', message: '把手机里的照片添加进来，会在后台上传。'),
              CupertinoButton.filled(onPressed: () => _add(context, ref), child: const Text('添加照片')),
            ],
          ),
        ),
        _ => TimelineGrid(
          count: count,
          assetAt: (i) => i < items.length ? items[i] : null,
          onNeed: (_) => ref.read(albumAssetsProvider(albumId).notifier).loadMore(),
          dateAt: (i) => i < items.length ? DateTime.fromMillisecondsSinceEpoch(items[i].takenAtMs) : null,
          subtitle: [title, '$count 项', if (uploading.isNotEmpty) '正在加入 ${uploading.length} 项'].join(' · '),
          onTap: (context, asset) => _removeSheet(context, ref, asset),
          leading: back,
          trailing: add,
          pendingCount: uploading.length,
          pendingBuilder: (context, i) => _PendingCell(item: uploading[i], albumId: albumId),
        ),
      },
    );
  }

  /// 点一张：拍摄时间，可以移出相册
  Future<void> _removeSheet(BuildContext context, WidgetRef ref, CloudAsset asset) async {
    unawaited(HapticFeedback.selectionClick());
    final remove = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        message: Text('拍摄于 ${formatTime(asset.takenAtMs)}'),
        actions: [
          CupertinoActionSheetAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(context, true),
            child: const Text('从相册移除'),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context), child: const Text('取消')),
      ),
    );
    if (remove != true) return;
    try {
      await ref.read(nativeProvider).cloud.removeAssets(albumId, [asset.id]);
      ref.read(albumAssetsProvider(albumId).notifier).removeLocally({asset.id});
      ref.read(albumMembersProvider(albumId).notifier).remove([asset.id]);
      ref.invalidate(cloudAlbumsProvider);
      if (context.mounted) showToast(context, '已从相册移除，照片仍在服务器上', icon: CupertinoIcons.minus_circle);
    } catch (error) {
      if (context.mounted) showToast(context, '移除失败：${errorText(error)}', icon: CupertinoIcons.xmark);
    }
  }
}

/// 正要加入相册的本机照片：右下角是上传状态；点开可以取消（还没上传的不再上传），失败的可以重试
class _PendingCell extends ConsumerWidget {
  const _PendingCell({required this.item, required this.albumId});

  final GridItem item;
  final String albumId;

  Future<void> _actions(BuildContext context, WidgetRef ref) async {
    final backup = ref.read(nativeProvider).backup;
    final failed = item.state == ItemBackupState.failed;
    final action = await showCupertinoModalPopup<String>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        message: Text([itemStateText(item.state), if (item.error != null) item.error!].join('\n')),
        actions: [
          if (failed)
            CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, 'retry'), child: const Text('立即重试')),
          if (item.state != ItemBackupState.inFlight)
            CupertinoActionSheetAction(
              isDestructiveAction: true,
              onPressed: () => Navigator.pop(context, 'cancel'),
              child: const Text('不加入相册'),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context), child: const Text('好')),
      ),
    );
    switch (action) {
      case 'retry':
        await backup.backUp([item.id], albumId);
      case 'cancel':
        await backup.cancel([item.id], albumId);
      default:
        return;
    }
    ref.invalidate(albumPendingProvider(albumId));
    ref.invalidate(gridPageProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return GestureDetector(
      onTap: () => _actions(context, ref),
      child: Stack(
        key: ValueKey(item.id),
        fit: StackFit.expand,
        children: [
          LocalThumbnail(item.id),
          const ColoredBox(color: Color(0x40FFFFFF)),
          if (item.mediaType == 'video')
            const Positioned(left: 5, bottom: 4, child: Shadowed(CupertinoIcons.videocam_fill, size: 16)),
          Positioned(right: 4, bottom: 4, child: StateBadge(item)),
        ],
      ),
    );
  }
}
