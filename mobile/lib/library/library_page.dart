import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../albums/tiles.dart';
import '../backup/format.dart';
import '../common/group.dart';
import '../common/theme.dart';
import '../state.dart';

/// 图库：服务端的全部照片按时间排列（与 iOS“照片”一致：新拍的在最下面，打开时停在最下面），
/// 上方浮着最上面一行的月份。按页顺序加载，未加载的先显示灰色占位。
class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({super.key});

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage> {
  final _scroll = ScrollController();

  /// 最上面一行第一张的序号（新拍的在前），用于显示月份
  final _topIndex = ValueNotifier<int>(0);

  static const _spacing = 2.0;
  static const _headerHeight = 64.0;

  @override
  void dispose() {
    _scroll.dispose();
    _topIndex.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final library = ref.watch(libraryProvider);
    // 有照片上传完成：刷新
    ref.listen(snapshotProvider, (previous, next) {
      final before = previous?.value?.counts.done;
      final after = next.value?.counts.done;
      if (before != null && after != null && after > before) ref.read(libraryProvider.notifier).refresh();
    });
    final padding = MediaQuery.paddingOf(context);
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
            : LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  final columns = math.max(3, (width / 130).floor());
                  final side = (width - (columns - 1) * _spacing) / columns;
                  final extent = side + _spacing;
                  final total = state.total;
                  final rows = (total + columns - 1) ~/ columns;
                  final topInset = padding.top + _headerHeight;
                  void updateTop() {
                    final offset = _scroll.hasClients ? _scroll.offset : 0.0;
                    final fromBottom = offset + constraints.maxHeight - topInset - padding.bottom;
                    final rowFromBottom = (fromBottom / extent).floor().clamp(0, rows - 1);
                    final chrono = (rows - 1 - rowFromBottom) * columns;
                    _topIndex.value = (total - 1 - chrono).clamp(0, total - 1);
                  }

                  WidgetsBinding.instance.addPostFrameCallback((_) => updateTop());
                  return Stack(
                    children: [
                      NotificationListener<ScrollNotification>(
                        onNotification: (_) {
                          updateTop();
                          return false;
                        },
                        child: CustomScrollView(
                          controller: _scroll,
                          reverse: true,
                          slivers: [
                            SliverPadding(padding: EdgeInsets.only(bottom: padding.bottom + 4)),
                            SliverFixedExtentList.builder(
                              itemExtent: extent,
                              itemCount: rows,
                              itemBuilder: (context, rowFromBottom) => _Row(
                                // 按时间从旧到新、从左到右排；最新的一行在最下面（可能不满）
                                firstChrono: (rows - 1 - rowFromBottom) * columns,
                                columns: columns,
                                total: total,
                                side: side,
                              ),
                            ),
                            SliverPadding(padding: EdgeInsets.only(top: topInset)),
                          ],
                        ),
                      ),
                      Positioned(
                        left: 0,
                        right: 0,
                        top: 0,
                        child: _Header(
                          height: topInset,
                          topIndex: _topIndex,
                          state: state,
                          onTap: () => _scroll.animateTo(
                            _scroll.position.maxScrollExtent,
                            duration: const Duration(milliseconds: 400),
                            curve: Curves.easeOutCubic,
                          ),
                        ),
                      ),
                    ],
                  );
                },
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

/// 上方浮着的月份（最上面一行），背景从不透明渐变到透明；点一下回到最早
class _Header extends StatelessWidget {
  const _Header({required this.height, required this.topIndex, required this.state, required this.onTap});

  final double height;
  final ValueNotifier<int> topIndex;
  final LibraryState state;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final background = context.resolve(CupertinoColors.systemBackground);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: height,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              background.withValues(alpha: 0.95),
              background.withValues(alpha: 0.75),
              background.withValues(alpha: 0),
            ],
            stops: const [0, 0.6, 1],
          ),
        ),
        alignment: Alignment.bottomLeft,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        child: ValueListenableBuilder<int>(
          valueListenable: topIndex,
          builder: (context, index, _) {
            final bucket = state.bucketAt(index);
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  bucket == null ? '图库' : '${bucket.year}年${bucket.month}月',
                  key: const ValueKey('library-month'),
                  style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700, color: context.label),
                ),
                Text('${state.total} 项', style: TextStyle(fontSize: 13, color: context.secondaryLabel)),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.firstChrono, required this.columns, required this.total, required this.side});

  final int firstChrono;
  final int columns;
  final int total;
  final double side;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: _LibraryPageState._spacing),
      child: Row(
        children: [
          for (var c = 0; c < columns; c++) ...[
            if (c > 0) const SizedBox(width: _LibraryPageState._spacing),
            SizedBox(
              width: side,
              height: side,
              child: firstChrono + c < total ? _Cell(index: total - 1 - (firstChrono + c)) : null,
            ),
          ],
        ],
      ),
    );
  }
}

/// 一张（index：新拍的在前的序号）
class _Cell extends ConsumerWidget {
  const _Cell({required this.index});

  final int index;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(libraryProvider).value;
    final asset = state != null && index < state.items.length ? state.items[index] : null;
    if (asset == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => ref.read(libraryProvider.notifier).ensureLoaded(index));
      return ColoredBox(color: context.resolve(CupertinoColors.systemGrey5));
    }
    return GestureDetector(
      onTap: () => showCupertinoModalPopup<void>(
        context: context,
        builder: (context) => CupertinoActionSheet(
          message: Text('拍摄于 ${formatTime(asset.takenAtMs)}'),
          cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context), child: const Text('好')),
        ),
      ),
      child: Stack(
        key: ValueKey(asset.id),
        fit: StackFit.expand,
        children: [
          CloudThumbnail(localIdentifier: asset.localIdentifier, url: asset.thumbUrl),
          if (asset.mediaType == 'video')
            const Positioned(left: 5, bottom: 4, child: Shadowed(CupertinoIcons.videocam_fill, size: 16)),
        ],
      ),
    );
  }
}
