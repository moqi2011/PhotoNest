import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/group.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';

/// 选择的目标：album 为 null 表示只备份到照片库
typedef AlbumChoice = ({CloudAlbum? album});

/// 选择备份页的目标云端相册（从底部弹出的整页）。返回 null 表示取消。
Future<AlbumChoice?> pickAlbum(BuildContext context, {String? current}) {
  return Navigator.of(
    context,
    rootNavigator: true,
  ).push(CupertinoPageRoute<AlbumChoice>(fullscreenDialog: true, builder: (_) => AlbumPickerPage(current: current)));
}

class AlbumPickerPage extends ConsumerWidget {
  const AlbumPickerPage({super.key, this.current});

  /// 当前选中的（显示勾）："" 是照片库
  final String? current;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albums = ref.watch(cloudAlbumsProvider);
    return CupertinoPageScaffold(
      backgroundColor: CupertinoColors.systemGroupedBackground,
      navigationBar: CupertinoNavigationBar(
        middle: const Text('备份到'),
        leading: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ),
      child: SafeArea(
        child: ListView(
          children: [
            Section(
              children: [
                CupertinoListTile(
                  leading: Icon(CupertinoIcons.add_circled, color: context.tint),
                  title: Text('新建相册…', style: TextStyle(color: context.tint)),
                  onTap: () => _create(context, ref),
                ),
                CupertinoListTile(
                  leading: Icon(CupertinoIcons.photo_on_rectangle, color: context.secondaryLabel),
                  title: const Text('照片库'),
                  subtitle: const Text('只备份，不加入相册'),
                  trailing: current == '' ? Icon(CupertinoIcons.checkmark, color: context.tint) : null,
                  onTap: () => Navigator.pop<AlbumChoice>(context, (album: null)),
                ),
              ],
            ),
            ...albums.when(
              loading: () => [const Padding(padding: EdgeInsets.all(24), child: CupertinoActivityIndicator())],
              error: (error, _) => [
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(
                    '读取云端相册失败：${errorText(error)}',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: context.secondaryLabel),
                  ),
                ),
                CupertinoButton(onPressed: () => ref.invalidate(cloudAlbumsProvider), child: const Text('重试')),
              ],
              data: (albums) => [
                if (albums.isNotEmpty)
                  Section(
                    header: '我的相册',
                    children: [
                      for (final album in albums)
                        CupertinoListTile(
                          leading: Icon(CupertinoIcons.rectangle_stack, color: context.tint),
                          title: Text(album.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                          additionalInfo: Text('${album.assetCount}'),
                          trailing: current == album.id ? Icon(CupertinoIcons.checkmark, color: context.tint) : null,
                          onTap: () => Navigator.pop<AlbumChoice>(context, (album: album)),
                        ),
                    ],
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    final title = await showCupertinoDialog<String>(context: context, builder: (_) => const _NewAlbumDialog());
    if (title == null || !context.mounted) return;
    try {
      final album = await ref.read(nativeProvider).cloud.createAlbum(title);
      ref.invalidate(cloudAlbumsProvider);
      if (context.mounted) Navigator.pop<AlbumChoice>(context, (album: album));
    } catch (error) {
      if (context.mounted) showToast(context, '新建相册失败：${errorText(error)}', icon: CupertinoIcons.xmark);
    }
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
