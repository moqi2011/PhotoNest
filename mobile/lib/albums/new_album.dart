import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/group.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';

/// 输入名称新建云端相册；取消或失败时返回 null（失败时提示）
Future<CloudAlbum?> createAlbum(BuildContext context, WidgetRef ref) async {
  final title = await showCupertinoDialog<String>(context: context, builder: (_) => const _NewAlbumDialog());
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

class _NewAlbumDialog extends StatefulWidget {
  const _NewAlbumDialog();

  @override
  State<_NewAlbumDialog> createState() => _NewAlbumDialogState();
}

class _NewAlbumDialogState extends State<_NewAlbumDialog> {
  final _controller = TextEditingController();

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
      title: const Text('新建相册'),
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
          child: const Text('创建'),
        ),
      ],
    );
  }
}
