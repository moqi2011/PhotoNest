import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
