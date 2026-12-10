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
import 'tiles.dart';

/// 一个云端相册：最前面是正要加入、还没传完的本机照片（带上传状态），后面是相册中的照片。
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
    // 已加入相册的不再显示在“正在上传”里
    final shown = {for (final a in items) a.id};
    final uploading = pending.where((p) => p.serverAssetId == null || !shown.contains(p.serverAssetId)).toList();
    return CupertinoPageScaffold(
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.metrics.extentAfter < 600) ref.read(albumAssetsProvider(albumId).notifier).loadMore();
          return false;
        },
        child: CustomScrollView(
          slivers: [
            CupertinoSliverNavigationBar(
              largeTitle: Text(title),
              trailing: CupertinoButton(
                key: const ValueKey('add-photos'),
                padding: EdgeInsets.zero,
                onPressed: () => _add(context, ref),
                child: const Icon(CupertinoIcons.add),
              ),
            ),
            CupertinoSliverRefreshControl(
              onRefresh: () {
                ref.invalidate(albumPendingProvider(albumId));
                return ref.refresh(albumAssetsProvider(albumId).future);
              },
            ),
            if (assets.hasError && state == null)
              SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyState(
                  icon: CupertinoIcons.exclamationmark_triangle,
                  title: '读取相册失败',
                  message: errorText(assets.error!),
                ),
              )
            else if (state == null)
              const SliverFillRemaining(hasScrollBody: false, child: Center(child: CupertinoActivityIndicator()))
            else if (items.isEmpty && uploading.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const EmptyState(
                      icon: CupertinoIcons.photo_on_rectangle,
                      title: '相册是空的',
                      message: '把手机里的照片添加进来，会在后台上传。',
                    ),
                    CupertinoButton.filled(onPressed: () => _add(context, ref), child: const Text('添加照片')),
                  ],
                ),
              )
            else ...[
              if (uploading.isNotEmpty) ...[
                _header(context, '正在加入 ${uploading.length} 项'),
                _grid(uploading.length, (i) => _PendingCell(item: uploading[i], albumId: albumId)),
                if (items.isNotEmpty) _header(context, '${items.length}${state.nextCursor == null ? '' : '+'} 项'),
              ],
              _grid(items.length, (i) => _AssetCell(asset: items[i], albumId: albumId)),
              if (state.loadingMore)
                const SliverToBoxAdapter(
                  child: Padding(padding: EdgeInsets.all(16), child: CupertinoActivityIndicator()),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 24)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _header(BuildContext context, String text) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
      child: Text(text, style: TextStyle(fontSize: 13, color: context.secondaryLabel)),
    ),
  );

  Widget _grid(int count, Widget Function(int) builder) => SliverGrid.builder(
    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: 100,
      mainAxisSpacing: 2,
      crossAxisSpacing: 2,
    ),
    itemCount: count,
    itemBuilder: (_, i) => builder(i),
  );
}

/// 相册中的一张：点开可以移出相册
class _AssetCell extends ConsumerWidget {
  const _AssetCell({required this.asset, required this.albumId});

  final CloudAsset asset;
  final String albumId;

  Future<void> _actions(BuildContext context, WidgetRef ref) async {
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

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return GestureDetector(
      onTap: () => _actions(context, ref),
      child: Stack(
        key: ValueKey(asset.id),
        fit: StackFit.expand,
        children: [
          CloudThumbnail(localIdentifier: asset.localIdentifier, url: asset.thumbUrl),
          if (asset.mediaType == 'video')
            const Positioned(left: 5, bottom: 4, child: Shadowed(CupertinoIcons.videocam_fill, size: 16)),
          if (asset.mediaType == 'live_photo')
            const Positioned(left: 5, top: 4, child: Shadowed(CupertinoIcons.circle_grid_hex, size: 15)),
        ],
      ),
    );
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
