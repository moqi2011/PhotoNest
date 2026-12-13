import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/group.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';
import 'new_album.dart';

/// 选择要加入的云端相册（从底部弹出的整页），可以新建；[exclude] 是当前所在的相册（不列出）。取消时 null
Future<CloudAlbum?> pickAlbum(BuildContext context, {String? exclude, required int count}) {
  return Navigator.of(context, rootNavigator: true).push(
    CupertinoPageRoute<CloudAlbum>(
      fullscreenDialog: true,
      builder: (_) => AlbumPickerPage(exclude: exclude, count: count),
    ),
  );
}

class AlbumPickerPage extends ConsumerWidget {
  const AlbumPickerPage({super.key, this.exclude, required this.count});

  final String? exclude;
  final int count;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albums = ref.watch(cloudAlbumsProvider);
    return CupertinoPageScaffold(
      backgroundColor: CupertinoColors.systemGroupedBackground,
      navigationBar: CupertinoNavigationBar(
        middle: Text('添加 $count 项到'),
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
                  key: const ValueKey('picker-new-album'),
                  leading: Icon(CupertinoIcons.add_circled, color: context.tint),
                  title: Text('新建相册…', style: TextStyle(color: context.tint)),
                  onTap: () async {
                    final album = await createAlbum(context, ref);
                    if (album != null && context.mounted) Navigator.pop(context, album);
                  },
                ),
              ],
            ),
            ...albums.when(
              loading: () => [const Padding(padding: EdgeInsets.all(24), child: CupertinoActivityIndicator())],
              error: (error, _) => [
                EmptyState(icon: CupertinoIcons.exclamationmark_triangle, title: '读取相册失败', message: errorText(error)),
                CupertinoButton(onPressed: () => ref.invalidate(cloudAlbumsProvider), child: const Text('重试')),
              ],
              data: (albums) => [
                if (albums.any((a) => a.id != exclude))
                  Section(
                    header: '我的相册',
                    children: [
                      for (final album in albums)
                        if (album.id != exclude)
                          CupertinoListTile(
                            leading: Icon(CupertinoIcons.rectangle_stack, color: context.tint),
                            title: Text(album.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                            additionalInfo: Text('${album.assetCount}'),
                            onTap: () => Navigator.pop(context, album),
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
}
