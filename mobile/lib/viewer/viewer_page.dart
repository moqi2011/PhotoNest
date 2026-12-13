import 'dart:async';
import 'dart:convert';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/group.dart';
import '../common/image_store.dart';
import '../common/theme.dart';
import '../common/thumbhash.dart';
import '../native/bridge.dart';
import '../state.dart';
import '../albums/tiles.dart' show isLivePhoto;
import 'actions.dart';
import 'info.dart';
import 'video.dart';

/// 大图浏览的照片来自哪里：图库（全部照片）或一个相册。序号与网格相同：新拍的在前
sealed class ViewerSource {
  const ViewerSource();
}

class LibrarySource extends ViewerSource {
  const LibrarySource();
}

class AlbumSource extends ViewerSource {
  const AlbumSource(this.albumId);

  final String albumId;
}

/// 当前来源里的照片：总数（含还没加载的）、第 index 张（没加载时 null）、要显示第 index 张时加载
class ViewerItems {
  const ViewerItems(this.count, this.assetAt, this.ensure);

  final int count;
  final CloudAsset? Function(int index) assetAt;
  final void Function(int index) ensure;
}

ViewerItems watchViewerItems(WidgetRef ref, ViewerSource source) {
  switch (source) {
    case LibrarySource():
      final state = ref.watch(libraryProvider).value;
      if (state == null) return ViewerItems(0, (_) => null, (_) {});
      return ViewerItems(
        state.total,
        (i) => i < state.items.length ? state.items[i] : null,
        ref.read(libraryProvider.notifier).ensureLoaded,
      );
    case AlbumSource(:final albumId):
      final state = ref.watch(albumAssetsProvider(albumId)).value;
      if (state == null) return ViewerItems(0, (_) => null, (_) {});
      final items = state.items;
      final albumCount = ref.watch(
        cloudAlbumsProvider.select((a) => a.value?.where((x) => x.id == albumId).firstOrNull?.assetCount),
      );
      return ViewerItems(
        albumItemCount(state, albumCount),
        (i) => i < items.length ? items[i] : null,
        (_) => ref.read(albumAssetsProvider(albumId).notifier).loadMore(),
      );
  }
}

/// 相册中的照片数：还有没加载的页时以相册的数量为准
int albumItemCount(AlbumAssetsState state, int? albumCount) =>
    state.nextCursor == null ? state.items.length : (albumCount ?? 0).clamp(state.items.length, 1 << 30);

/// 打开大图：从第 index 张（新拍的在前）开始。盖在标签栏上面，下拉关闭时能看到下面的网格
Future<void> openViewer(BuildContext context, ViewerSource source, int index) {
  unawaited(HapticFeedback.selectionClick());
  return Navigator.of(context, rootNavigator: true).push(
    PageRouteBuilder<void>(
      opaque: false,
      transitionDuration: const Duration(milliseconds: 220),
      reverseTransitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (_, _, _) => ViewerPage(source: source, initialIndex: index),
      transitionsBuilder: (_, animation, _, child) => FadeTransition(opacity: animation, child: child),
    ),
  );
}

/// 大图浏览（文档 07 第 5.2 节）：左右翻页（没加载的先占位，翻到时加载）、双指缩放、双击放大、下拉关闭；
/// 点一下显示 / 隐藏上下两栏
class ViewerPage extends ConsumerStatefulWidget {
  const ViewerPage({super.key, required this.source, required this.initialIndex});

  final ViewerSource source;
  final int initialIndex;

  @override
  ConsumerState<ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends ConsumerState<ViewerPage> with SingleTickerProviderStateMixin {
  PageController? _pages;

  /// 当前页（按时间从旧到新，与网格从左到右一致：往左滑看更新的）
  int _page = 0;
  var _chrome = true;
  var _zoomed = false;

  /// 下拉关闭：拖动的距离
  double _drag = 0;
  late final AnimationController _dragBack = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  )..addListener(() => setState(() => _drag = _dragFrom * (1 - Curves.easeOut.transform(_dragBack.value))));
  double _dragFrom = 0;

  @override
  void dispose() {
    _pages?.dispose();
    _dragBack.dispose();
    super.dispose();
  }

  int _indexOf(int page, int count) => count - 1 - page;

  void _onDragUpdate(DragUpdateDetails details) {
    if (_zoomed) return;
    _dragBack.stop();
    setState(() => _drag += details.delta.dy);
  }

  void _onDragEnd(DragEndDetails details) {
    if (_zoomed) return;
    if (_drag.abs() > 120 || details.velocity.pixelsPerSecond.dy.abs() > 800) {
      Navigator.pop(context);
      return;
    }
    _dragFrom = _drag;
    _dragBack.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final items = watchViewerItems(ref, widget.source);
    if (items.count == 0) {
      // 最后一张被移走了
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.maybePop(context);
      });
      return const ColoredBox(color: CupertinoColors.black);
    }
    final pages = _pages ??= PageController(
      initialPage: _page = (items.count - 1 - widget.initialIndex).clamp(0, items.count - 1),
    );
    if (_page >= items.count) _page = items.count - 1;
    final index = _indexOf(_page, items.count);
    final asset = items.assetAt(index);
    final fade = (1 - _drag.abs() / 400).clamp(0.0, 1.0);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: CupertinoPageScaffold(
        backgroundColor: CupertinoColors.black.withValues(alpha: fade),
        child: Stack(
          children: [
            GestureDetector(
              onVerticalDragUpdate: _onDragUpdate,
              onVerticalDragEnd: _onDragEnd,
              onTap: () => setState(() => _chrome = !_chrome),
              child: Transform.translate(
                offset: Offset(0, _drag),
                child: Transform.scale(
                  scale: 1 - (_drag.abs() / 2000).clamp(0.0, 0.25),
                  child: PageView.builder(
                    key: const ValueKey('viewer-pages'),
                    controller: pages,
                    physics: _zoomed ? const NeverScrollableScrollPhysics() : const PageScrollPhysics(),
                    itemCount: items.count,
                    onPageChanged: (page) => setState(() {
                      _page = page;
                      _zoomed = false;
                    }),
                    itemBuilder: (context, page) {
                      final i = _indexOf(page, items.count);
                      final asset = items.assetAt(i);
                      if (asset == null) {
                        WidgetsBinding.instance.addPostFrameCallback((_) => items.ensure(i));
                        return const Center(child: CupertinoActivityIndicator(color: CupertinoColors.white));
                      }
                      if (asset.mediaType == 'video') {
                        return VideoSlide(
                          key: ValueKey('slide-${asset.id}'),
                          asset: asset,
                          poster: AssetImageLayers(asset: asset),
                          active: page == _page,
                          showControls: _chrome,
                        );
                      }
                      return ViewerSlide(
                        key: ValueKey('slide-${asset.id}'),
                        asset: asset,
                        onZoomChanged: (zoomed) {
                          if (zoomed != _zoomed) setState(() => _zoomed = zoomed);
                        },
                      );
                    },
                  ),
                ),
              ),
            ),
            AnimatedOpacity(
              opacity: _chrome && _drag == 0 ? 1 : 0,
              duration: const Duration(milliseconds: 150),
              child: IgnorePointer(
                ignoring: !_chrome,
                child: Stack(
                  children: [
                    _TopBar(asset: asset),
                    if (asset != null) ViewerToolbar(source: widget.source, asset: asset),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 上方一栏：返回、拍摄日期与时间
class _TopBar extends StatelessWidget {
  const _TopBar({required this.asset});

  final CloudAsset? asset;

  @override
  Widget build(BuildContext context) {
    final t = asset == null ? null : DateTime.fromMillisecondsSinceEpoch(asset!.takenAtMs);
    String two(int n) => n.toString().padLeft(2, '0');
    return Positioned(
      left: 0,
      right: 0,
      top: 0,
      child: Container(
        padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x99000000), Color(0x00000000)],
          ),
        ),
        child: SizedBox(
          height: 52,
          child: Row(
            children: [
              CupertinoButton(
                key: const ValueKey('viewer-close'),
                onPressed: () => Navigator.maybePop(context),
                child: const Icon(CupertinoIcons.chevron_back, color: CupertinoColors.white),
              ),
              Expanded(
                child: t == null
                    ? const SizedBox.shrink()
                    : Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            '${t.year}年${t.month}月${t.day}日',
                            style: const TextStyle(
                              color: CupertinoColors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (isLivePhoto(asset!)) ...[
                                Container(
                                  key: const ValueKey('viewer-live-badge'),
                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                  decoration: BoxDecoration(
                                    border: Border.all(color: const Color(0xCCFFFFFF)),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: const Text('实况', style: TextStyle(color: Color(0xCCFFFFFF), fontSize: 10)),
                                ),
                                const SizedBox(width: 6),
                              ],
                              Text(
                                '${two(t.hour)}:${two(t.minute)}',
                                style: const TextStyle(color: Color(0xCCFFFFFF), fontSize: 12),
                              ),
                            ],
                          ),
                        ],
                      ),
              ),
              const SizedBox(width: 56),
            ],
          ),
        ),
      ),
    );
  }
}

/// 下方工具栏：收藏、详情、删除；相册里另有“从相册移除”
class ViewerToolbar extends ConsumerWidget {
  const ViewerToolbar({super.key, required this.source, required this.asset});

  final ViewerSource source;
  final CloudAsset asset;

  Future<void> _removeFromAlbum(BuildContext context, WidgetRef ref, String albumId) async {
    final confirmed = await confirmAction(context, title: '从相册移除这张照片？', message: '照片仍保留在图库中。', action: '从相册移除');
    if (!confirmed) return;
    try {
      await ref.read(nativeProvider).cloud.removeAssets(albumId, [asset.id]);
      ref.read(albumAssetsProvider(albumId).notifier).removeLocally({asset.id});
      ref.read(albumMembersProvider(albumId).notifier).remove([asset.id]);
      ref.invalidate(cloudAlbumsProvider);
      if (context.mounted) showToast(context, '已从相册移除，照片仍在服务器上', icon: CupertinoIcons.minus_circle);
    } catch (error) {
      if (context.mounted) showToast(context, '移除失败：${errorText(error)}', icon: CupertinoIcons.xmark);
    }
  }

  String? get albumId => switch (source) {
    AlbumSource(:final albumId) => albumId,
    LibrarySource() => null,
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albumId = this.albumId;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [Color(0x99000000), Color(0x00000000)],
          ),
        ),
        child: SizedBox(
          height: 52,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              CupertinoButton(
                key: const ValueKey('viewer-favorite'),
                onPressed: () {
                  HapticFeedback.selectionClick();
                  setFavorite(context, ref, {asset.id}, !asset.isFavorite, albumId: albumId);
                },
                child: Icon(
                  asset.isFavorite ? CupertinoIcons.heart_fill : CupertinoIcons.heart,
                  color: CupertinoColors.white,
                ),
              ),
              CupertinoButton(
                key: const ValueKey('viewer-info'),
                onPressed: () => showAssetInfo(context, asset.id),
                child: const Icon(CupertinoIcons.info, color: CupertinoColors.white),
              ),
              if (albumId != null)
                CupertinoButton(
                  key: const ValueKey('viewer-remove-from-album'),
                  onPressed: () => _removeFromAlbum(context, ref, albumId),
                  child: const Icon(CupertinoIcons.minus_circle, color: CupertinoColors.white),
                ),
              CupertinoButton(
                key: const ValueKey('viewer-delete'),
                onPressed: () => deleteAssets(context, ref, {asset.id}, albumId: albumId),
                child: const Icon(CupertinoIcons.delete, color: CupertinoColors.white),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 一页：可缩放的照片。先显示 ThumbHash 与缓存的缩略图，再换成本机大图（有的话）或服务端的 preview
class ViewerSlide extends ConsumerStatefulWidget {
  const ViewerSlide({super.key, required this.asset, required this.onZoomChanged});

  final CloudAsset asset;
  final void Function(bool zoomed) onZoomChanged;

  @override
  ConsumerState<ViewerSlide> createState() => _ViewerSlideState();
}

class _ViewerSlideState extends ConsumerState<ViewerSlide> {
  final _transform = TransformationController();
  Offset? _doubleTapAt;

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  bool get _isZoomed => _transform.value.getMaxScaleOnAxis() > 1.01;

  void _onDoubleTap() {
    if (_isZoomed) {
      _transform.value = Matrix4.identity();
      widget.onZoomChanged(false);
      return;
    }
    final at = _doubleTapAt ?? Offset.zero;
    const scale = 2.5;
    _transform.value = Matrix4.identity()
      ..translateByDouble(-at.dx * (scale - 1), -at.dy * (scale - 1), 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
    widget.onZoomChanged(true);
  }

  @override
  Widget build(BuildContext context) {
    final asset = widget.asset;
    return GestureDetector(
      onDoubleTapDown: (details) => _doubleTapAt = details.localPosition,
      onDoubleTap: _onDoubleTap,
      child: InteractiveViewer(
        transformationController: _transform,
        minScale: 1,
        maxScale: 5,
        panEnabled: _isZoomed,
        onInteractionEnd: (_) {
          widget.onZoomChanged(_isZoomed);
          setState(() {});
        },
        child: Center(
          child: isLivePhoto(asset)
              ? LivePhotoLayer(
                  asset: asset,
                  child: AssetImageLayers(asset: asset),
                )
              : AssetImageLayers(asset: asset),
        ),
      ),
    );
  }
}

/// 照片的几层：ThumbHash（模糊）→ 缩略图 → 大图，按原图宽高比居中显示
class AssetImageLayers extends ConsumerWidget {
  const AssetImageLayers({super.key, required this.asset});

  final CloudAsset asset;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final store = ref.watch(imageStoreProvider);
    final local = asset.localIdentifier;
    final localImage = local == null ? null : ref.watch(localImageProvider(local));
    final preview = resolveServerUrl(ref, asset.previewUrl);
    final thumb = resolveServerUrl(ref, asset.thumbUrl);
    Widget? full;
    if (localImage?.value case final bytes?) {
      full = Image.memory(bytes, key: const ValueKey('viewer-local'), fit: BoxFit.contain, gaplessPlayback: true);
    } else if (preview != null && (localImage == null || localImage.hasValue)) {
      // 本机没有这张，或本机只有 iCloud 上的原图：用服务端的大图
      full = Image(
        key: const ValueKey('viewer-preview'),
        image: CloudImage(store, asset.id, ImageKind.preview, preview),
        fit: BoxFit.contain,
        gaplessPlayback: true,
        frameBuilder: (_, child, frame, sync) => sync || frame != null ? child : const SizedBox.shrink(),
      );
    }
    final layers = Stack(
      fit: StackFit.expand,
      children: [
        if (asset.thumbhash case final hash?) Image(image: ThumbHashImage(hash), fit: BoxFit.fill),
        if (thumb != null)
          Image(image: CloudImage(store, asset.id, ImageKind.thumb, thumb), fit: BoxFit.contain, gaplessPlayback: true),
        ?full,
      ],
    );
    final ratio = _aspectRatio(asset);
    if (ratio == null) return full ?? layers;
    return AspectRatio(aspectRatio: ratio, child: layers);
  }

  static double? _aspectRatio(CloudAsset asset) {
    final w = asset.width, h = asset.height;
    if (w != null && h != null && w > 0 && h > 0) return w / h;
    if (asset.thumbhash case final hash?) {
      try {
        return thumbHashAspectRatio(base64Decode(hash));
      } on FormatException {
        return null;
      }
    }
    return null;
  }
}
