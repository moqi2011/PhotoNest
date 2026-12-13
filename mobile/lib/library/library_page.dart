import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/group.dart';
import '../common/timeline_grid.dart';
import '../common/theme.dart';
import '../viewer/actions.dart';
import '../viewer/viewer_page.dart';
import '../state.dart';

/// 图库：服务端的全部照片按时间排列。总数与月份来自每月统计，内容按页顺序加载
class LibraryPage extends ConsumerWidget {
  const LibraryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final library = ref.watch(libraryProvider);
    // 有照片上传完成：刷新
    ref.listen(snapshotProvider, (previous, next) {
      final before = previous?.value?.counts.done;
      final after = next.value?.counts.done;
      if (before != null && after != null && after > before) ref.read(libraryProvider.notifier).refresh();
    });
    ref.listen(resumeCountProvider, (_, _) => ref.read(libraryProvider.notifier).refresh());
    return CupertinoPageScaffold(
      child: library.when(
        loading: () => const Center(child: CupertinoActivityIndicator()),
        error: (error, _) => _message(
          EmptyState(icon: CupertinoIcons.exclamationmark_triangle, title: '读取图库失败', message: errorText(error)),
        ),
        data: (state) => state.total == 0
            ? _message(
                const EmptyState(
                  icon: CupertinoIcons.photo_on_rectangle,
                  title: '还没有照片',
                  message: '在相册中添加手机里的照片，上传后这里按时间显示全部照片。',
                ),
              )
            : TimelineGrid(
                count: state.total,
                assetAt: (i) => i < state.items.length ? state.items[i] : null,
                onNeed: ref.read(libraryProvider.notifier).ensureLoaded,
                dateAt: (i) {
                  if (i < state.items.length) return DateTime.fromMillisecondsSinceEpoch(state.items[i].takenAtMs);
                  final bucket = state.bucketAt(i);
                  return bucket == null ? null : DateTime(bucket.year, bucket.month);
                },
                subtitle: '${state.total} 项',
                onTap: (context, index) => openViewer(context, const LibrarySource(), index),
                selectionBar: (context, selected, done) => selectionActions(context, ref, selected, done),
                zoom: ref.watch(gridZoomProvider),
                onZoom: ref.read(gridZoomProvider.notifier).step,
              ),
      ),
    );
  }

  Widget _message(Widget child) => CustomScrollView(
    slivers: [
      const CupertinoSliverNavigationBar(largeTitle: Text('图库')),
      SliverFillRemaining(hasScrollBody: false, child: child),
    ],
  );
}
