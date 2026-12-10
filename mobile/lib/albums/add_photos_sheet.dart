import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backup/notices.dart';
import '../common/group.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';
import 'tiles.dart';

/// 从底部上拉的“添加照片”：本机相册网格，勾选后点“添加”，在后台上传并加入相册（已在服务端的直接加入）。
/// 已在相册中的照片显示灰色的勾，不能再选。返回添加的数量，取消时 null。
Future<int?> showAddPhotos(BuildContext context, {required String albumId, required String title}) {
  return showCupertinoSheet<int>(
    context: context,
    showDragHandle: true,
    scrollableBuilder: (context, controller) => AddPhotosSheet(albumId: albumId, title: title, controller: controller),
  );
}

class AddPhotosSheet extends ConsumerStatefulWidget {
  const AddPhotosSheet({super.key, required this.albumId, required this.title, this.controller});

  final String albumId;
  final String title;
  final ScrollController? controller;

  @override
  ConsumerState<AddPhotosSheet> createState() => _AddPhotosSheetState();
}

class _AddPhotosSheetState extends ConsumerState<AddPhotosSheet> {
  /// 勾选的本机照片（localIdentifier → 条目）
  final _selected = <String, GridItem>{};
  var _adding = false;

  Future<void> _add() async {
    if (_selected.isEmpty || _adding) return;
    setState(() => _adding = true);
    final items = _selected.values.toList();
    try {
      await ref.read(nativeProvider).backup.backUp([for (final i in items) i.id], widget.albumId);
      // 已在服务端的会直接加入相册：先标出来，免得再次打开时还能选
      ref.read(albumMembersProvider(widget.albumId).notifier).add([
        for (final i in items)
          if (i.serverAssetId != null) i.serverAssetId!,
      ]);
      ref.invalidate(gridPageProvider);
      ref.invalidate(albumPendingProvider(widget.albumId));
      if (mounted) Navigator.pop(context, items.length);
    } catch (error) {
      if (mounted) {
        setState(() => _adding = false);
        showToast(context, '添加失败：${errorText(error)}', icon: CupertinoIcons.xmark);
      }
    }
  }

  void _toggle(GridItem item, bool inAlbum) {
    if (inAlbum) {
      showToast(context, '已在相册中', icon: CupertinoIcons.checkmark);
      return;
    }
    if (item.state == ItemBackupState.skipped) {
      showToast(context, '服务器上已彻底删除，不再备份', icon: CupertinoIcons.slash_circle);
      return;
    }
    setState(() => _selected.containsKey(item.id) ? _selected.remove(item.id) : _selected[item.id] = item);
  }

  @override
  Widget build(BuildContext context) {
    final authorization = ref.watch(authorizationProvider).value;
    final snapshot = ref.watch(snapshotProvider).value;
    final first = ref.watch(gridPageProvider(0));
    final total = first.value?.total ?? 0;
    final members = ref.watch(albumMembersProvider(widget.albumId)).value ?? const <String>{};
    final count = _selected.length;
    return CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(
        automaticallyImplyLeading: false,
        leading: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        middle: Text(count == 0 ? '添加到“${widget.title}”' : '已选择 $count 项'),
        trailing: CupertinoButton(
          key: const ValueKey('add-confirm'),
          padding: EdgeInsets.zero,
          onPressed: count == 0 || _adding ? null : _add,
          child: _adding
              ? const CupertinoActivityIndicator()
              : const Text('添加', style: TextStyle(fontWeight: FontWeight.w600)),
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: CustomScrollView(
          controller: widget.controller,
          slivers: [
            SliverToBoxAdapter(
              child: Column(children: backupNotices(context, ref, snapshot, authorization, errors: false)),
            ),
            if (first.hasValue && total == 0)
              SliverFillRemaining(hasScrollBody: false, child: _empty(snapshot, authorization))
            else
              SliverPadding(
                padding: const EdgeInsets.only(top: 2, bottom: 24),
                sliver: SliverGrid.builder(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 100,
                    mainAxisSpacing: 2,
                    crossAxisSpacing: 2,
                  ),
                  itemCount: total,
                  itemBuilder: (context, index) => _PickCell(
                    index: index,
                    albumId: widget.albumId,
                    members: members,
                    selected: _selected,
                    onTap: _toggle,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _empty(BackupSnapshot? s, PhotoAuthorization? authorization) {
    final allowed = authorization == PhotoAuthorization.authorized || authorization == PhotoAuthorization.limited;
    if (!allowed) {
      return const EmptyState(
        icon: CupertinoIcons.photo_on_rectangle,
        title: '允许访问相册',
        message: '允许访问后，这里显示手机里的照片与视频。',
      );
    }
    if (s?.isRunning ?? false) return const EmptyState(icon: CupertinoIcons.photo_on_rectangle, title: '正在读取相册…');
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const EmptyState(icon: CupertinoIcons.photo_on_rectangle, title: '还没有读取相册'),
          CupertinoButton.filled(onPressed: ref.read(nativeProvider).backup.start, child: const Text('读取相册')),
        ],
      ),
    );
  }
}

class _PickCell extends ConsumerWidget {
  const _PickCell({
    required this.index,
    required this.albumId,
    required this.members,
    required this.selected,
    required this.onTap,
  });

  final int index;
  final String albumId;
  final Set<String> members;
  final Map<String, GridItem> selected;
  final void Function(GridItem item, bool inAlbum) onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final page = ref.watch(gridPageProvider(index ~/ gridPageSize)).value;
    final offset = index % gridPageSize;
    final item = page != null && offset < page.items.length ? page.items[offset] : null;
    if (item == null) return ColoredBox(color: context.resolve(CupertinoColors.systemGrey5));
    final inAlbum = isInAlbum(item, albumId, members);
    final isSelected = selected.containsKey(item.id);
    return GestureDetector(
      onTap: () => onTap(item, inAlbum),
      child: Stack(
        key: ValueKey(item.id),
        fit: StackFit.expand,
        children: [
          LocalThumbnail(item.id),
          if (inAlbum) const ColoredBox(color: Color(0x88FFFFFF)),
          if (isSelected) const ColoredBox(color: Color(0x33FFFFFF)),
          if (item.mediaType == 'video')
            const Positioned(left: 5, bottom: 4, child: Shadowed(CupertinoIcons.videocam_fill, size: 16)),
          Positioned(right: 4, bottom: 4, child: StateBadge(item)),
          Positioned(
            right: 5,
            top: 5,
            child: inAlbum
                ? Icon(
                    CupertinoIcons.checkmark_circle_fill,
                    key: const ValueKey('in-album'),
                    size: 22,
                    color: context.resolve(CupertinoColors.systemGrey),
                  )
                : SelectionMark(selected: isSelected),
          ),
        ],
      ),
    );
  }
}
