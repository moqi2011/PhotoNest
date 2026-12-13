import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';

import '../albums/tiles.dart';
import '../native/bridge.dart';
import 'theme.dart';

/// 按时间排列的照片网格（图库、相册共用），与 iOS“照片”一致：方形网格，按时间从旧到新、从左到右排，
/// 新拍的在最下面（最后一行可能不满），打开时停在最下面；上方浮着最上面一行的月份。
///
/// 照片按“新拍的在前”的序号提供：[assetAt] 还没加载的返回 null（显示灰色占位），并调用 [onNeed] 加载。
/// [pendingCount] 张“正在加入”的本机照片排在所有照片之后（最下面），由 [pendingBuilder] 绘制。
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

  @override
  State<TimelineGrid> createState() => _TimelineGridState();
}

class _TimelineGridState extends State<TimelineGrid> {
  final _scroll = ScrollController();

  /// 最上面一行第一张的序号（按时间从旧到新）
  final _topChrono = ValueNotifier<int>(0);

  /// 上一次显示的月份（最上面一行还没加载时沿用）
  DateTime? _lastDate;

  static const spacing = 2.0;
  static const _titleHeight = 80.0;
  static const _barHeight = 44.0;

  @override
  void dispose() {
    _scroll.dispose();
    _topChrono.dispose();
    super.dispose();
  }

  int get _total => widget.count + widget.pendingCount;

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
        final columns = math.max(3, (width / 130).floor());
        final side = (width - (columns - 1) * spacing) / columns;
        final extent = side + spacing;
        final total = _total;
        final rows = (total + columns - 1) ~/ columns;
        void updateTop() {
          final offset = _scroll.hasClients ? _scroll.offset : 0.0;
          final fromBottom = offset + constraints.maxHeight - topInset - padding.bottom;
          final rowFromBottom = (fromBottom / extent).floor().clamp(0, rows - 1);
          _topChrono.value = (rows - 1 - rowFromBottom) * columns;
        }

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) updateTop();
        });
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
                    itemBuilder: (context, rowFromBottom) =>
                        _row(context, (rows - 1 - rowFromBottom) * columns, columns, side),
                  ),
                  SliverPadding(padding: EdgeInsets.only(top: topInset)),
                ],
              ),
            ),
            _header(context, topInset, padding.top, hasBar),
          ],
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
    return GestureDetector(
      onTap: () => widget.onTap(context, index),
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
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                  child: ValueListenableBuilder<int>(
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
                            widget.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 13, color: context.secondaryLabel),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
