import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../albums/album_picker.dart';
import '../common/group.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';

/// 对云端照片的操作（大图与网格多选共用）：改完先在本地的图库、相册列表里更新，不重新读取

/// 收藏或取消收藏；[albumId] 是当前所在的相册（它的列表也要更新）
Future<bool> setFavorite(BuildContext context, WidgetRef ref, Set<String> ids, bool favorite, {String? albumId}) async {
  try {
    await ref.read(nativeProvider).cloud.setFavorite(ids.toList(), favorite);
  } catch (error) {
    if (context.mounted) showToast(context, '操作失败：${errorText(error)}', icon: CupertinoIcons.xmark);
    return false;
  }
  void edit(CloudAsset asset) => asset.isFavorite = favorite;
  ref.read(libraryProvider.notifier).updateLocally(ids, edit);
  if (albumId != null) ref.read(albumAssetsProvider(albumId).notifier).updateLocally(ids, edit);
  return true;
}

/// 删除（确认后进服务端的回收站），之后几秒内可以撤销。返回是否删除了
Future<bool> deleteAssets(BuildContext context, WidgetRef ref, Set<String> ids, {String? albumId}) async {
  final n = ids.length;
  final confirmed = await confirmAction(
    context,
    title: n == 1 ? '删除这张照片？' : '删除这 $n 项？',
    message: '会从图库和所有相册中移除，移到服务器的回收站（手机里的照片不受影响）。',
    action: n == 1 ? '删除照片' : '删除 $n 项',
  );
  if (!confirmed || !context.mounted) return false;
  final cloud = ref.read(nativeProvider).cloud;
  try {
    await cloud.deleteAssets(ids.toList());
  } catch (error) {
    if (context.mounted) showToast(context, '删除失败：${errorText(error)}', icon: CupertinoIcons.xmark);
    return false;
  }
  ref.read(libraryProvider.notifier).removeLocally(ids);
  if (albumId != null) ref.read(albumAssetsProvider(albumId).notifier).removeLocally(ids);
  ref.invalidate(cloudAlbumsProvider);
  if (!context.mounted) return true;
  final library = ref.read(libraryProvider.notifier);
  final album = albumId == null ? null : ref.read(albumAssetsProvider(albumId).notifier);
  showUndoBar(context, n == 1 ? '已删除' : '已删除 $n 项', () async {
    await cloud.restoreAssets(ids.toList());
    await library.refresh();
    await album?.refreshHead();
    ref.invalidate(cloudAlbumsProvider);
  });
  return true;
}

/// 选一个相册（可以新建），把这些照片加入。返回是否加入了
Future<bool> addToAlbum(BuildContext context, WidgetRef ref, Set<String> ids, {String? currentAlbumId}) async {
  final album = await pickAlbum(context, exclude: currentAlbumId, count: ids.length);
  if (album == null || !context.mounted) return false;
  try {
    await ref.read(nativeProvider).cloud.addAssets(album.id, ids.toList());
  } catch (error) {
    if (context.mounted) showToast(context, '添加失败：${errorText(error)}', icon: CupertinoIcons.xmark);
    return false;
  }
  ref.read(albumMembersProvider(album.id).notifier).add(ids);
  ref.invalidate(albumAssetsProvider(album.id));
  ref.invalidate(cloudAlbumsProvider);
  if (context.mounted) showToast(context, '已添加到“${album.title}”');
  return true;
}

/// 从相册移除这些照片（照片仍在图库中）。返回是否移除了
Future<bool> removeFromAlbum(BuildContext context, WidgetRef ref, String albumId, Set<String> ids) async {
  final n = ids.length;
  final confirmed = await confirmAction(
    context,
    title: n == 1 ? '从相册移除这张照片？' : '从相册移除这 $n 项？',
    message: '照片仍保留在图库中。',
    action: '从相册移除',
  );
  if (!confirmed || !context.mounted) return false;
  try {
    await ref.read(nativeProvider).cloud.removeAssets(albumId, ids.toList());
  } catch (error) {
    if (context.mounted) showToast(context, '移除失败：${errorText(error)}', icon: CupertinoIcons.xmark);
    return false;
  }
  ref.read(albumAssetsProvider(albumId).notifier).removeLocally(ids);
  ref.read(albumMembersProvider(albumId).notifier).remove(ids);
  ref.invalidate(cloudAlbumsProvider);
  if (context.mounted) showToast(context, '已从相册移除，照片仍在服务器上', icon: CupertinoIcons.minus_circle);
  return true;
}

/// 网格多选时下方工具栏的按钮：添加到相册、收藏、（相册中）从相册移除、删除。没选时都不能点
List<Widget> selectionActions(
  BuildContext context,
  WidgetRef ref,
  List<CloudAsset> selected,
  VoidCallback done, {
  String? albumId,
}) {
  final ids = {for (final a in selected) a.id};
  final enabled = ids.isNotEmpty;
  final allFavorite = enabled && selected.every((a) => a.isFavorite);
  Widget button(String key, IconData icon, Future<bool> Function() action, {bool destructive = false}) =>
      CupertinoButton(
        key: ValueKey(key),
        onPressed: enabled
            ? () async {
                if (await action()) done();
              }
            : null,
        child: Icon(icon, color: enabled && destructive ? CupertinoColors.systemRed.resolveFrom(context) : null),
      );
  return [
    button('selection-add-to-album', CupertinoIcons.rectangle_stack_badge_plus, () {
      return addToAlbum(context, ref, ids, currentAlbumId: albumId);
    }),
    button(
      'selection-favorite',
      allFavorite ? CupertinoIcons.heart_fill : CupertinoIcons.heart,
      () => setFavorite(context, ref, ids, !allFavorite, albumId: albumId),
    ),
    if (albumId != null)
      button('selection-remove-from-album', CupertinoIcons.minus_circle, () {
        return removeFromAlbum(context, ref, albumId, ids);
      }),
    button(
      'selection-delete',
      CupertinoIcons.delete,
      () => deleteAssets(context, ref, ids, albumId: albumId),
      destructive: true,
    ),
  ];
}
