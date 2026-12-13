import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

import '../albums/tiles.dart';
import '../native/bridge.dart';
import 'theme.dart';

/// 按时间排列的照片网格（图库、相册共用），与 iOS“照片”一致：方形网格，按时间从旧到新、从左到右排，
/// 新拍的在最下面（最后一行可能不满），打开时停在最下面；上方浮着最上面一行的月份。
///
/// 照片按“新拍的在前”的序号提供：[assetAt] 还没加载的返回 null（显示灰色占位），并调用 [onNeed] 加载。
/// [pendingCount] 张“正在加入”的本机照片排在所有照片之后（最下面），由 [pendingBuilder] 绘制。
///
/// 给了 [selectionBar] 时可以多选：月份右边的“选择”进入，点一张勾选 / 取消，横向拖动连续选择（拖到上下边缘时自动滚动），
/// 下方是 [selectionBar] 画的工具栏（操作完成后调用 done 退出选择）。
///
/// 每行张数由 [zoom] 决定（手机竖屏每行几张，宽屏按比例多放），两指捏合时调用 [onZoom]，手指下的照片保持在原处。
class TimelineGrid extends StatefulWidget {
  const TimelineGrid({
    super.key,
    required this.count,
    required this.assetAt,
    required this.onNeed,
    required this.dateAt,
    required this.subtitle,
    required this.onTap,
    this.leading,
    this.trailing,
    this.pendingCount = 0,
    this.pendingBuilder,
    this.empty,
    this.selectionBar,
    this.zoom = 3,
    this.onZoom,
  });

  /// 照片总数（含还没加载的）
  final int count;

  /// 第 index 张（新拍的在前），还没加载时 null
  final CloudAsset? Function(int index) assetAt;

  /// 显示到了还没加载的第 index 张
  final void Function(int index) onNeed;

  /// 第 index 张的拍摄时间（用于上方的月份），不知道时 null
  final DateTime? Function(int index) dateAt;

  /// 月份下面的一行小字（如“227 项”“旅行 · 13 项”）
  final String subtitle;

  /// 点第 index 张（新拍的在前）
  final void Function(BuildContext context, int index) onTap;

  /// 上方左右的按钮（返回、添加）
  final Widget? leading;
  final Widget? trailing;

  /// 最下面“正在加入”的本机照片：第 index 张（新加入的在前）
  final int pendingCount;
  final Widget Function(BuildContext context, int index)? pendingBuilder;

  /// 没有照片时显示（在上方栏下面）
  final Widget? empty;

  /// 多选时下方工具栏的按钮：selected 是选中的照片（按选择的先后），done 退出选择
  final List<Widget> Function(BuildContext context, List<CloudAsset> selected, VoidCallback done)? selectionBar;

  /// 手机竖屏每行几张
  final int zoom;

  /// 捏合：closer 是两指靠近（每行更多张）
  final void Function({required bool closer})? onZoom;

  @override
  State<TimelineGrid> createState() => _TimelineGridState();
}

class _TimelineGridState extends State<TimelineGrid> {
  final _scroll = ScrollController();

  /// 最上面一行第一张的序号（按时间从旧到新）
  final _topChrono = ValueNotifier<int>(0);

  /// 上一次显示的月份（最上面一行还没加载时沿用）
  DateTime? _lastDate;

  /// 多选：null 表示不在选择中
  Map<String, CloudAsset>? _selected;

  /// 拖动选择：起点、开始时已选的、是选上还是取消
  int? _dragAnchor;
  Map<String, CloudAsset> _dragBase = {};
  bool _dragSelects = true;
  Offset? _dragPosition;
  Timer? _autoScroll;

  /// 拖动选择时把位置换成格子：当前的布局
  _Geometry? _geometry;

  /// 捏合：按下的手指、两指开始时的距离、这次捏合是否已经切换过
  final _pointers = <int, Offset>{};
  double? _pinchStart;
  var _pinchDone = false;

  /// 切换每行张数后要保持在原处的照片：按时间从旧到新的序号、在屏幕上的高度
  (int, double)? _zoomAnchor;

  static const spacing = 2.0;
  static const _toolbarHeight = 50.0;
  static const _titleHeight = 80.0;
  static const _barHeight = 44.0;

  @override
  void dispose() {
    _autoScroll?.cancel();
    _scroll.dispose();
    _topChrono.dispose();
    super.dispose();
  }

  int get _total => widget.count + widget.pendingCount;

  bool get _selecting => _selected != null;

  bool get _pinching => _pointers.length >= 2;

  void _pointerDown(PointerDownEvent event) {
    if (widget.onZoom == null) return;
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length == 2) {
      final [a, b] = _pointers.values.toList();
      _pinchStart = (a - b).distance;
      _pinchDone = false;
      setState(() {}); // 捏合时不滚动
    }
  }

  void _pointerMove(PointerMoveEvent event) {
    if (!_pointers.containsKey(event.pointer)) return;
    _pointers[event.pointer] = event.localPosition;
    final start = _pinchStart;
    if (_pointers.length != 2 || start == null || start == 0 || _pinchDone) return;
    final [a, b] = _pointers.values.toList();
    final ratio = (a - b).distance / start;
    if (ratio > 0.8 && ratio < 1.25) return;
    _pinchDone = true;
    final focal = (a + b) / 2;
    final chrono = _rowChronoAt(focal);
    if (chrono != null) _zoomAnchor = (chrono, focal.dy);
    HapticFeedback.selectionClick();
    widget.onZoom!(closer: ratio <= 0.8);
  }

  void _pointerUp(PointerEvent event) {
    if (_pointers.remove(event.pointer) == null) return;
    if (_pointers.length < 2 && _pinchStart != null) {
      _pinchStart = null;
      setState(() {});
    }
  }

  /// 位置所在那一行的第一张（按时间从旧到新）
  int? _rowChronoAt(Offset local) {
    final g = _geometry;
    if (g == null || !_scroll.hasClients) return null;
    final fromBottom = g.viewportHeight - local.dy + _scroll.offset - g.bottomPadding;
    final rowFromBottom = (fromBottom / g.extent).floor().clamp(0, g.rows - 1);
    return (g.rows - 1 - rowFromBottom) * g.columns;
  }

  /// 切换每行张数后：把 [_zoomAnchor] 那张所在的行滚回手指下
  void _restoreAnchor() {
    final anchor = _zoomAnchor;
    final g = _geometry;
    _zoomAnchor = null;
    if (anchor == null || g == null || !_scroll.hasClients) return;
    final (chrono, dy) = anchor;
    final rowFromBottom = g.rows - 1 - chrono ~/ g.columns;
    final offset = g.bottomPadding + rowFromBottom * g.extent + g.extent / 2 - (g.viewportHeight - dy);
    _scroll.jumpTo(offset.clamp(0.0, _scroll.position.maxScrollExtent));
  }

  void _startSelecting() => setState(() => _selected = {});

  void _stopSelecting() {
    if (!mounted) return;
    setState(() => _selected = null);
  }

  void _toggle(CloudAsset asset) {
    HapticFeedback.selectionClick();
    setState(() {
      final selected = _selected!;
      selected.containsKey(asset.id) ? selected.remove(asset.id) : selected[asset.id] = asset;
    });
  }

  /// 按格子里的位置（相对网格左上角）找按时间从旧到新的序号；不在照片上时 null
  int? _chronoAt(Offset local) {
    final g = _geometry;
    if (g == null || !_scroll.hasClients) return null;
    final fromBottom = g.viewportHeight - local.dy + _scroll.offset - g.bottomPadding;
    if (fromBottom < 0) return null;
    final rowFromBottom = (fromBottom / g.extent).floor();
    if (rowFromBottom >= g.rows) return null;
    final column = (local.dx / g.extent).floor().clamp(0, g.columns - 1);
    final chrono = (g.rows - 1 - rowFromBottom) * g.columns + column;
    return chrono < widget.count ? chrono : null;
  }

  void _dragStart(DragStartDetails details) {
    final chrono = _chronoAt(details.localPosition);
    final asset = chrono == null ? null : widget.assetAt(_assetIndex(chrono)!);
    if (chrono == null || asset == null) return;
    _dragAnchor = chrono;
    _dragBase = Map.of(_selected!);
    _dragSelects = !_dragBase.containsKey(asset.id);
    _dragPosition = details.localPosition;
    _applyDrag(chrono);
  }

  void _dragUpdate(DragUpdateDetails details) {
    if (_dragAnchor == null) return;
    _dragPosition = details.localPosition;
    final chrono = _chronoAt(details.localPosition);
    if (chrono != null) _applyDrag(chrono);
    // 拖到上下边缘：自动滚动
    final g = _geometry!;
    final nearTop = details.localPosition.dy < g.topInset + 40;
    final nearBottom = details.localPosition.dy > g.viewportHeight - g.bottomPadding - 20;
    if ((nearTop || nearBottom) && _autoScroll == null) {
      _autoScroll = Timer.periodic(const Duration(milliseconds: 16), (_) => _autoScrollTick());
    } else if (!nearTop && !nearBottom) {
      _stopAutoScroll();
    }
  }

  void _autoScrollTick() {
    final position = _dragPosition;
    final g = _geometry;
    if (position == null || g == null || !_scroll.hasClients) return _stopAutoScroll();
    // 列表是倒着的：offset 变大是往上（更早的）
    final up = position.dy < g.topInset + 40;
    final max = _scroll.position.maxScrollExtent;
    final next = (_scroll.offset + (up ? 12 : -12)).clamp(0.0, max);
    if (next == _scroll.offset) return;
    _scroll.jumpTo(next);
    final chrono = _chronoAt(position);
    if (chrono != null) _applyDrag(chrono);
  }

  void _stopAutoScroll() {
    _autoScroll?.cancel();
    _autoScroll = null;
  }

  void _dragEnd() {
    _stopAutoScroll();
    _dragAnchor = null;
    _dragPosition = null;
  }

  /// 起点到 [chrono] 之间（已加载的）照片全部选上或全部取消，其余保持拖动开始时的样子
  void _applyDrag(int chrono) {
    final anchor = _dragAnchor!;
    final next = Map.of(_dragBase);
    for (var c = math.min(anchor, chrono); c <= math.max(anchor, chrono); c++) {
      final asset = widget.assetAt(_assetIndex(c)!);
      if (asset == null) continue;
      _dragSelects ? next[asset.id] = asset : next.remove(asset.id);
    }
    if (next.length != _selected!.length) HapticFeedback.selectionClick();
    setState(() => _selected = next);
  }

  /// 按时间从旧到新的序号 → 照片序号（新拍的在前）；“正在加入”的返回 null
  int? _assetIndex(int chrono) => chrono < widget.count ? widget.count - 1 - chrono : null;

  DateTime? _dateForChrono(int chrono) {
    final index = _assetIndex(chrono) ?? 0;
    return widget.count == 0 ? null : widget.dateAt(index);
  }

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final hasBar = widget.leading != null || widget.trailing != null;
    final topInset = padding.top + (hasBar ? _barHeight : 0) + _titleHeight;
    if (_total == 0) {
      return Stack(
        children: [
          Padding(
            padding: EdgeInsets.only(top: topInset, bottom: padding.bottom),
            child: widget.empty ?? const SizedBox.shrink(),
          ),
          _header(context, topInset, padding.top, hasBar),
        ],
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final columns = math.max(widget.zoom, (width / (390 / widget.zoom)).round());
        final side = (width - (columns - 1) * spacing) / columns;
        final extent = side + spacing;
        final total = _total;
        final rows = (total + columns - 1) ~/ columns;
        final bottomPadding = padding.bottom + 4 + (_selecting ? _toolbarHeight : 0);
        _geometry = _Geometry(
          columns: columns,
          rows: rows,
          extent: extent,
          viewportHeight: constraints.maxHeight,
          topInset: topInset,
          bottomPadding: bottomPadding,
        );
        void updateTop() {
          final offset = _scroll.hasClients ? _scroll.offset : 0.0;
          final fromBottom = offset + constraints.maxHeight - topInset - bottomPadding;
          final rowFromBottom = (fromBottom / extent).floor().clamp(0, rows - 1);
          _topChrono.value = (rows - 1 - rowFromBottom) * columns;
        }

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (_zoomAnchor != null) _restoreAnchor();
          updateTop();
        });
        final grid = NotificationListener<ScrollNotification>(
          onNotification: (_) {
            updateTop();
            return false;
          },
          child: CustomScrollView(
            controller: _scroll,
            reverse: true,
            physics: _pinching ? const NeverScrollableScrollPhysics() : null,
            slivers: [
              SliverPadding(padding: EdgeInsets.only(bottom: bottomPadding)),
              SliverFixedExtentList.builder(
                itemExtent: extent,
                itemCount: rows,
                itemBuilder: (context, rowFromBottom) =>
                    _row(context, (rows - 1 - rowFromBottom) * columns, columns, side),
              ),
              SliverPadding(padding: EdgeInsets.only(top: topInset)),
            ],
          ),
        );
        return Listener(
          onPointerDown: _pointerDown,
          onPointerMove: _pointerMove,
          onPointerUp: _pointerUp,
          onPointerCancel: _pointerUp,
          child: Stack(
            children: [
              if (_selecting)
                // 横向开始的拖动是连续选择（之后可以上下拖），竖向的仍是滚动
                RawGestureDetector(
                  key: const ValueKey('grid-drag-select'),
                  gestures: {
                    HorizontalDragGestureRecognizer:
                        GestureRecognizerFactoryWithHandlers<HorizontalDragGestureRecognizer>(
                          HorizontalDragGestureRecognizer.new,
                          (r) => r
                            ..onStart = _dragStart
                            ..onUpdate = _dragUpdate
                            ..onEnd = ((_) => _dragEnd())
                            ..onCancel = _dragEnd,
                        ),
                  },
                  child: grid,
                )
              else
                grid,
              _header(context, topInset, padding.top, hasBar),
              if (_selected case final selected?)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: _SelectionToolbar(
                    height: _toolbarHeight,
                    bottomInset: padding.bottom,
                    children: widget.selectionBar!(context, selected.values.toList(), _stopSelecting),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _row(BuildContext context, int firstChrono, int columns, double side) {
    return Padding(
      padding: const EdgeInsets.only(top: spacing),
      child: Row(
        children: [
          for (var c = 0; c < columns; c++) ...[
            if (c > 0) const SizedBox(width: spacing),
            SizedBox(width: side, height: side, child: _cell(context, firstChrono + c)),
          ],
        ],
      ),
    );
  }

  Widget? _cell(BuildContext context, int chrono) {
    if (chrono >= _total) return null;
    final index = _assetIndex(chrono);
    if (index == null) {
      // “正在加入”的：按时间从旧到新排，最新加入的在最后
      final pending = widget.pendingCount - 1 - (chrono - widget.count);
      return widget.pendingBuilder?.call(context, pending);
    }
    final asset = widget.assetAt(index);
    if (asset == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => widget.onNeed(index));
      return ColoredBox(color: context.resolve(CupertinoColors.systemGrey5));
    }
    final selected = _selected?.containsKey(asset.id);
    return GestureDetector(
      onTap: () => selected == null ? widget.onTap(context, index) : _toggle(asset),
      child: Stack(
        key: ValueKey(asset.id),
        fit: StackFit.expand,
        children: [
          CloudThumbnail(
            assetId: asset.id,
            localIdentifier: asset.localIdentifier,
            url: asset.thumbUrl,
            thumbhash: asset.thumbhash,
          ),
          AssetBadges(asset),
          if (selected == true) ...[
            const ColoredBox(color: Color(0x33FFFFFF)),
            Positioned(
              right: 4,
              bottom: 4,
              child: SelectionMark(key: ValueKey('selected-${asset.id}'), selected: true),
            ),
          ],
        ],
      ),
    );
  }

  /// 上方浮着的一栏：返回 / 添加按钮，最上面一行的月份；背景从不透明渐变到透明，点月份回到最早
  Widget _header(BuildContext context, double height, double statusBar, bool hasBar) {
    final background = context.resolve(CupertinoColors.systemBackground);
    return Positioned(
      left: 0,
      right: 0,
      top: 0,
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
        padding: EdgeInsets.only(top: statusBar),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (hasBar)
              SizedBox(
                height: _barHeight,
                child: Row(children: [?widget.leading, const Spacer(), ?widget.trailing]),
              ),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (_scroll.hasClients) {
                    _scroll.animateTo(
                      _scroll.position.maxScrollExtent,
                      duration: const Duration(milliseconds: 400),
                      curve: Curves.easeOutCubic,
                    );
                  }
                },
                child: Container(
                  alignment: Alignment.bottomLeft,
                  padding: const EdgeInsets.fromLTRB(16, 0, 12, 14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(child: _monthTitle(context)),
                      if (widget.selectionBar != null && widget.count > 0) _selectButton(context),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// “选择” / “取消”：圆角的小按钮，与 iOS“照片”一致
  Widget _selectButton(BuildContext context) {
    return CupertinoButton(
      key: ValueKey(_selecting ? 'select-cancel' : 'select'),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      minimumSize: const Size(0, 30),
      color: context.resolve(CupertinoColors.tertiarySystemFill),
      borderRadius: BorderRadius.circular(15),
      onPressed: _selecting ? _stopSelecting : _startSelecting,
      child: Text(
        _selecting ? '取消' : '选择',
        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: context.label),
      ),
    );
  }

  Widget _monthTitle(BuildContext context) {
    final selected = _selected;
    return ValueListenableBuilder<int>(
      valueListenable: _topChrono,
      builder: (context, chrono, _) {
        final date = _dateForChrono(chrono) ?? _lastDate;
        _lastDate = date;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              date == null ? ' ' : '${date.year}年${date.month}月',
              key: const ValueKey('timeline-month'),
              style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700, color: context.label),
            ),
            Text(
              selected == null ? widget.subtitle : (selected.isEmpty ? '选择项目' : '已选择 ${selected.length} 项'),
              key: const ValueKey('timeline-subtitle'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: context.secondaryLabel),
            ),
          ],
        );
      },
    );
  }
}

class _Geometry {
  const _Geometry({
    required this.columns,
    required this.rows,
    required this.extent,
    required this.viewportHeight,
    required this.topInset,
    required this.bottomPadding,
  });

  final int columns;
  final int rows;
  final double extent;
  final double viewportHeight;
  final double topInset;
  final double bottomPadding;
}

/// 多选时下方的工具栏
class _SelectionToolbar extends StatelessWidget {
  const _SelectionToolbar({required this.height, required this.bottomInset, required this.children});

  final double height;
  final double bottomInset;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('selection-toolbar'),
      height: height + bottomInset,
      padding: EdgeInsets.only(bottom: bottomInset),
      decoration: BoxDecoration(
        color: context.resolve(CupertinoColors.systemBackground).withValues(alpha: 0.94),
        border: Border(top: BorderSide(color: context.resolve(CupertinoColors.separator), width: 0.5)),
      ),
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: children),
    );
  }
}
