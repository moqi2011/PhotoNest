import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backup/notices.dart';
import '../common/group.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';
import 'album_page.dart';
import 'new_album.dart';
import 'status_line.dart';
import 'tiles.dart';

/// 首页：云端相册。上方是上传状态（点开是备份详情），右上角新建相册，点相册进入。
class AlbumsPage extends ConsumerWidget {
  const AlbumsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albums = ref.watch(cloudAlbumsProvider);
    final snapshot = ref.watch(snapshotProvider).value;
    final authorization = ref.watch(authorizationProvider).value;
    return CupertinoPageScaffold(
      child: CustomScrollView(
        slivers: [
          CupertinoSliverNavigationBar(
            largeTitle: const Text('相册'),
            trailing: CupertinoButton(
              key: const ValueKey('new-album'),
              padding: EdgeInsets.zero,
              onPressed: () async {
                final album = await createAlbum(context, ref);
                if (album != null && context.mounted) openAlbum(context, album);
              },
              child: const Icon(CupertinoIcons.add),
            ),
          ),
          CupertinoSliverRefreshControl(onRefresh: () => ref.refresh(cloudAlbumsProvider.future)),
          if (snapshot != null)
            SliverToBoxAdapter(
              child: Column(
                children: [
                  // 相册权限的提醒放到添加照片时，这里只提醒上一轮的错误
                  ...backupNotices(context, ref, snapshot, authorization, permission: false),
                  if (snapshot.counts.selected > 0 || snapshot.isRunning) StatusLine(snapshot: snapshot),
                ],
              ),
            ),
          ...albums.when(
            loading: () => [
              const SliverFillRemaining(hasScrollBody: false, child: Center(child: CupertinoActivityIndicator())),
            ],
            error: (error, _) => [
              SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyState(
                  icon: CupertinoIcons.exclamationmark_triangle,
                  title: '读取相册失败',
                  message: errorText(error),
                ),
              ),
            ],
            data: (albums) => [
              if (albums.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: EmptyState(
                    icon: CupertinoIcons.rectangle_stack,
                    title: '还没有相册',
                    message: '点右上角的 ＋ 新建相册，再把手机里的照片添加进去。',
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  sliver: SliverGrid.builder(
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 200,
                      mainAxisSpacing: 16,
                      crossAxisSpacing: 14,
                      childAspectRatio: 0.82,
                    ),
                    itemCount: albums.length,
                    itemBuilder: (context, index) => _AlbumCard(album: albums[index]),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

void openAlbum(BuildContext context, CloudAlbum album) => Navigator.push(
  context,
  CupertinoPageRoute<void>(
    builder: (_) => AlbumPage(albumId: album.id, title: album.title),
    title: album.title,
  ),
);

class _AlbumCard extends StatelessWidget {
  const _AlbumCard({required this.album});

  final CloudAlbum album;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: ValueKey(album.id),
      onTap: () => openAlbum(context, album),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox.expand(
                child: album.coverLocalIdentifier == null && album.coverUrl == null
                    ? ColoredBox(
                        color: context.resolve(CupertinoColors.systemGrey5),
                        child: Icon(CupertinoIcons.photo_on_rectangle, size: 40, color: context.tertiaryLabel),
                      )
                    : CloudThumbnail(
                        assetId: album.coverAssetId,
                        localIdentifier: album.coverLocalIdentifier,
                        url: album.coverUrl,
                      ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            album.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500, color: context.label),
          ),
          Text('${album.assetCount}', style: TextStyle(fontSize: 13, color: context.secondaryLabel)),
        ],
      ),
    );
  }
}
