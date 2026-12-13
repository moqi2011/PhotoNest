import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/group.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';

/// 输入名称新建云端相册；取消或失败时返回 null（失败时提示）
Future<CloudAlbum?> createAlbum(BuildContext context, WidgetRef ref) async {
  final title = await showCupertinoDialog<String>(context: context, builder: (_) => const AlbumTitleDialog());
  if (title == null || !context.mounted) return null;
  try {
    final album = await ref.read(nativeProvider).cloud.createAlbum(title);
    ref.invalidate(cloudAlbumsProvider);
    return album;
  } catch (error) {
    if (context.mounted) showToast(context, '新建相册失败：${errorText(error)}', icon: CupertinoIcons.xmark);
    return null;
  }
}

/// 输入相册名称：新建（[initial] 为 null）或重命名
class AlbumTitleDialog extends StatefulWidget {
  const AlbumTitleDialog({super.key, this.initial});

  final String? initial;

  @override
  State<AlbumTitleDialog> createState() => _AlbumTitleDialogState();
}

class _AlbumTitleDialogState extends State<AlbumTitleDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final title = _controller.text.trim();
    if (title.isNotEmpty) Navigator.pop(context, title);
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoAlertDialog(
      title: Text(widget.initial == null ? '新建相册' : '重命名相册'),
      content: Padding(
        padding: const EdgeInsets.only(top: 12),
        child: CupertinoTextField(
          key: const ValueKey('album-title'),
          controller: _controller,
          placeholder: '相册名称',
          autofocus: true,
          maxLength: 200,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        CupertinoDialogAction(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        CupertinoDialogAction(
          isDefaultAction: true,
          onPressed: _controller.text.trim().isEmpty ? null : _submit,
          child: Text(widget.initial == null ? '创建' : '存储'),
        ),
      ],
    );
  }
}

/// 重命名相册；返回新名称，取消或失败时 null（失败时提示）
Future<String?> renameAlbum(BuildContext context, WidgetRef ref, String albumId, String current) async {
  final title = await showCupertinoDialog<String>(
    context: context,
    builder: (_) => AlbumTitleDialog(initial: current),
  );
  if (title == null || title == current || !context.mounted) return null;
  try {
    await ref.read(nativeProvider).cloud.renameAlbum(albumId, title);
    ref.invalidate(cloudAlbumsProvider);
    return title;
  } catch (error) {
    if (context.mounted) showToast(context, '重命名失败：${errorText(error)}', icon: CupertinoIcons.xmark);
    return null;
  }
}

/// 确认后删除相册（照片仍在服务端）；返回是否删除了
Future<bool> deleteAlbum(BuildContext context, WidgetRef ref, String albumId, String title) async {
  final confirmed = await confirmAction(
    context,
    title: '删除相册“$title”？',
    message: '相册中的照片仍保留在图库中；还没传完的照片仍会备份，但不再加入这个相册。',
    action: '删除相册',
  );
  if (!confirmed || !context.mounted) return false;
  try {
    await ref.read(nativeProvider).cloud.deleteAlbum(albumId);
  } catch (error) {
    if (context.mounted) showToast(context, '删除失败：${errorText(error)}', icon: CupertinoIcons.xmark);
    return false;
  }
  ref.invalidate(cloudAlbumsProvider);
  ref.invalidate(gridPageProvider);
  return true;
}
