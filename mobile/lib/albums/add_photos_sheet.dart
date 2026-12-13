import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backup/notices.dart';
import '../common/drag_select.dart';
import '../common/group.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';
import 'tiles.dart';

/// 从底部上拉的“添加照片”：本机照片按拍摄日期分组，勾选后点“添加”，在后台上传并加入相册（已在服务端的直接加入）。
/// 每天的标题右边可以全选；横向拖动连选；上方切换“全部 / 未备份”。
/// 已在相册中的照片显示灰色的勾，不能再选。返回添加的数量，取消时 null。
Future<int?> showAddPhotos(BuildContext context, {required String albumId, required String title}) {
  return showCupertinoSheet<int>(
    context: context,
    showDragHandle: true,
    scrollableBuilder: (context, controller) => AddPhotosSheet(albumId: albumId, title: title, controller: controller),
  );
}

const _weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

/// “2026-12-09” → “12月9日 周三”（不是今年的带上年份），今天、昨天直接写；null → “日期未知”
String formatDay(String? day, DateTime now) {
  if (day == null) return '日期未知';
  final parts = day.split('-').map(int.parse).toList();
  final date = DateTime(parts[0], parts[1], parts[2]);
  final today = DateTime(now.year, now.month, now.day);
  final diff = today.difference(date).inDays;
  if (diff == 0) return '今天';
  if (diff == 1) return '昨天';
  final text = '${date.month}月${date.day}日 ${_weekdays[date.weekday - 1]}';
  return date.year == now.year ? text : '${date.year}年$text';
}

/// 分组网格中的一行：一天的标题，或这一天的第 row 行照片
class _Row {
  const _Row.header(this.day, this.start, this.count) : first = -1;
  const _Row.cells(this.day, this.start, this.count, this.first);

  final DayCount day;

  /// 这一天第一张的序号与张数
  final int start;
  final int count;

  /// 这一行第一张的序号；标题为 -1
  final int first;

  bool get isHeader => first < 0;
}

class AddPhotosSheet extends ConsumerStatefulWidget {
  const AddPhotosSheet({super.key, required this.albumId, required this.title, this.controller});

  final String albumId;
  final String title;
  final ScrollController? controller;

  @override
  ConsumerState<AddPhotosSheet> createState() => _AddPhotosSheetState();
}

class _AddPhotosSheetState extends ConsumerState<AddPhotosSheet> {
  /// 勾选的本机照片（localIdentifier → 条目）
  final _selected = <String, GridItem>{};
  var _adding = false;
  var _notBackedUp = false;
  ScrollController? _ownController;

  ScrollController get _controller => widget.controller ?? (_ownController ??= ScrollController());

  /// 拖动连选：起点、开始时已选的、是选上还是取消
  int? _anchor;
  Map<String, GridItem> _base = {};
  var _selects = true;

  static const _headerHeight = 44.0;
  static const _spacing = 2.0;

  @override
  void dispose() {
    _ownController?.dispose();
    super.dispose();
  }

  Set<String> get _members => ref.read(albumMembersProvider(widget.albumId)).value ?? const <String>{};

  /// 可以勾选：不在相册中，服务端也没有彻底删除
  bool _selectable(GridItem item) =>
      !isInAlbum(item, widget.albumId, _members) && item.state != ItemBackupState.skipped;

  Future<void> _add() async {
    if (_selected.isEmpty || _adding) return;
    setState(() => _adding = true);
    final items = _selected.values.toList();
    try {
      await ref.read(nativeProvider).backup.backUp([for (final i in items) i.id], widget.albumId);
      // 已在服务端的会直接加入相册：先标出来，免得再次打开时还能选
      ref.read(albumMembersProvider(widget.albumId).notifier).add([
        for (final i in items)
          if (i.serverAssetId != null) i.serverAssetId!,
      ]);
      ref.invalidate(gridPageProvider);
      ref.invalidate(albumPendingProvider(widget.albumId));
      if (mounted) Navigator.pop(context, items.length);
    } catch (error) {
      if (mounted) {
        setState(() => _adding = false);
        showToast(context, '添加失败：${errorText(error)}', icon: CupertinoIcons.xmark);
      }
    }
  }

  void _toggle(GridItem item, bool inAlbum) {
    if (inAlbum) {
      showToast(context, '已在相册中', icon: CupertinoIcons.checkmark);
      return;
    }
    if (item.state == ItemBackupState.skipped) {
      showToast(context, '服务器上已彻底删除，不再备份', icon: CupertinoIcons.slash_circle);
      return;
    }
    setState(() => _selected.containsKey(item.id) ? _selected.remove(item.id) : _selected[item.id] = item);
  }

  /// 一天的“全选 / 取消”：可以选的都已选上时取消，否则全部选上
  void _toggleDay(List<GridItem> items) {
    final selectable = items.where(_selectable).toList();
    if (selectable.isEmpty) return;
    HapticFeedback.selectionClick();
    final all = selectable.every((i) => _selected.containsKey(i.id));
    setState(() {
      for (final item in selectable) {
        all ? _selected.remove(item.id) : _selected[item.id] = item;
      }
    });
  }

  GridItem? _itemAt(int index) {
    final page = ref.read(gridPageProvider((index ~/ gridPageSize, _notBackedUp))).value;
    final offset = index % gridPageSize;
    return page != null && offset < page.items.length ? page.items[offset] : null;
  }

  void _dragStart(int index) {
    final item = _itemAt(index);
    if (item == null || !_selectable(item)) return;
    _anchor = index;
    _base = Map.of(_selected);
    _selects = !_base.containsKey(item.id);
    _dragTo(index);
  }

  void _dragTo(int index) {
    final anchor = _anchor;
    if (anchor == null) return;
    final next = Map.of(_base);
    for (var i = math.min(anchor, index); i <= math.max(anchor, index); i++) {
      final item = _itemAt(i);
      if (item == null || !_selectable(item)) continue;
      _selects ? next[item.id] = item : next.remove(item.id);
    }
    if (next.length != _selected.length) HapticFeedback.selectionClick();
    setState(() {
      _selected
        ..clear()
        ..addAll(next);
    });
  }

  @override
  Widget build(BuildContext context) {
    final authorization = ref.watch(authorizationProvider).value;
    final snapshot = ref.watch(snapshotProvider).value;
    final days = ref.watch(gridDaysProvider(_notBackedUp));
    final members = ref.watch(albumMembersProvider(widget.albumId)).value ?? const <String>{};
    final count = _selected.length;
    final dayList = days.value ?? const <DayCount>[];
    return CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(
        automaticallyImplyLeading: false,
        leading: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        middle: Text(count == 0 ? '添加到“${widget.title}”' : '已选择 $count 项'),
        trailing: CupertinoButton(
          key: const ValueKey('add-confirm'),
          padding: EdgeInsets.zero,
          onPressed: count == 0 || _adding ? null : _add,
          child: _adding
              ? const CupertinoActivityIndicator()
              : const Text('添加', style: TextStyle(fontWeight: FontWeight.w600)),
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: DragSelectRegion(
          controller: _controller,
          onStart: _dragStart,
          onUpdate: _dragTo,
          child: CustomScrollView(
            controller: _controller,
            slivers: [
              SliverToBoxAdapter(
                child: Column(children: backupNotices(context, ref, snapshot, authorization, errors: false)),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: CupertinoSlidingSegmentedControl<bool>(
                    key: const ValueKey('filter'),
                    groupValue: _notBackedUp,
                    onValueChanged: (value) => setState(() => _notBackedUp = value ?? false),
                    children: const {false: Text('全部'), true: Text('未备份')},
                  ),
                ),
              ),
              if (days.hasValue && dayList.isEmpty)
                SliverFillRemaining(hasScrollBody: false, child: _empty(snapshot, authorization))
              else
                SliverPadding(
                  padding: const EdgeInsets.only(bottom: 24),
                  sliver: SliverLayoutBuilder(
                    builder: (context, constraints) => _grid(context, dayList, members, constraints.crossAxisExtent),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 按天分组的网格：一行是一天的标题或一行照片，行高固定，可以只构建看得见的
  Widget _grid(BuildContext context, List<DayCount> days, Set<String> members, double width) {
    final columns = math.max(3, (width / (100 + _spacing)).ceil());
    final side = (width - (columns - 1) * _spacing) / columns;
    final rows = <_Row>[];
    var start = 0;
    for (final day in days) {
      rows.add(_Row.header(day, start, day.count));
      for (var first = start; first < start + day.count; first += columns) {
        rows.add(_Row.cells(day, start, day.count, first));
      }
      start += day.count;
    }
    final now = DateTime.now();
    return SliverVariedExtentList.builder(
      itemCount: rows.length,
      itemExtentBuilder: (index, _) =>
          index >= rows.length ? null : (rows[index].isHeader ? _headerHeight : side + _spacing),
      itemBuilder: (context, index) {
        final row = rows[index];
        if (row.isHeader) {
          return _DayHeader(
            key: ValueKey('day-${row.day.day}'),
            title: formatDay(row.day.day, now),
            range: (row.start, row.count, _notBackedUp),
            selected: _selected,
            selectable: _selectable,
            onToggle: _toggleDay,
          );
        }
        final end = math.min(row.first + columns, row.start + row.count);
        return Padding(
          padding: const EdgeInsets.only(bottom: _spacing),
          child: Row(
            children: [
              for (var i = row.first; i < row.first + columns; i++) ...[
                if (i > row.first) const SizedBox(width: _spacing),
                SizedBox(
                  width: side,
                  height: side,
                  child: i < end
                      ? DragSelectTarget(
                          index: i,
                          child: _PickCell(
                            index: i,
                            notBackedUp: _notBackedUp,
                            albumId: widget.albumId,
                            members: members,
                            selected: _selected,
                            onTap: _toggle,
                          ),
                        )
                      : null,
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _empty(BackupSnapshot? s, PhotoAuthorization? authorization) {
    final allowed = authorization == PhotoAuthorization.authorized || authorization == PhotoAuthorization.limited;
    if (!allowed) {
      return const EmptyState(
        icon: CupertinoIcons.photo_on_rectangle,
        title: '允许访问相册',
        message: '允许访问后，这里显示手机里的照片与视频。',
      );
    }
    if (s?.isRunning ?? false) return const EmptyState(icon: CupertinoIcons.photo_on_rectangle, title: '正在读取相册…');
    if (_notBackedUp && (s?.counts.total ?? 0) > 0) {
      return const EmptyState(icon: CupertinoIcons.checkmark_circle, title: '全部照片都已备份');
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const EmptyState(icon: CupertinoIcons.photo_on_rectangle, title: '还没有读取相册'),
          CupertinoButton.filled(onPressed: ref.read(nativeProvider).backup.start, child: const Text('读取相册')),
        ],
      ),
    );
  }
}

/// 一天的标题，右边“全选 / 取消”
class _DayHeader extends ConsumerWidget {
  const _DayHeader({
    super.key,
    required this.title,
    required this.range,
    required this.selected,
    required this.selectable,
    required this.onToggle,
  });

  final String title;
  final (int, int, bool) range;
  final Map<String, GridItem> selected;
  final bool Function(GridItem item) selectable;
  final void Function(List<GridItem> items) onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(gridRangeProvider(range)).value;
    final candidates = items?.where(selectable).toList() ?? const <GridItem>[];
    final all = candidates.isNotEmpty && candidates.every((i) => selected.containsKey(i.id));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 4, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: context.label),
            ),
          ),
          if (candidates.isNotEmpty)
            CupertinoButton(
              key: const ValueKey('day-toggle'),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              onPressed: () => onToggle(items!),
              child: Text(all ? '取消' : '全选', style: const TextStyle(fontSize: 15)),
            ),
        ],
      ),
    );
  }
}

class _PickCell extends ConsumerWidget {
  const _PickCell({
    required this.index,
    required this.notBackedUp,
    required this.albumId,
    required this.members,
    required this.selected,
    required this.onTap,
  });

  final int index;
  final bool notBackedUp;
  final String albumId;
  final Set<String> members;
  final Map<String, GridItem> selected;
  final void Function(GridItem item, bool inAlbum) onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final page = ref.watch(gridPageProvider((index ~/ gridPageSize, notBackedUp))).value;
    final offset = index % gridPageSize;
    final item = page != null && offset < page.items.length ? page.items[offset] : null;
    if (item == null) return ColoredBox(color: context.resolve(CupertinoColors.systemGrey5));
    final inAlbum = isInAlbum(item, albumId, members);
    final isSelected = selected.containsKey(item.id);
    return GestureDetector(
      onTap: () => onTap(item, inAlbum),
      child: Stack(
        key: ValueKey(item.id),
        fit: StackFit.expand,
        children: [
          LocalThumbnail(item.id),
          if (inAlbum) const ColoredBox(color: Color(0x88FFFFFF)),
          if (isSelected) const ColoredBox(color: Color(0x33FFFFFF)),
          if (item.mediaType == 'video')
            const Positioned(left: 5, bottom: 4, child: Shadowed(CupertinoIcons.videocam_fill, size: 16)),
          Positioned(right: 4, bottom: 4, child: StateBadge(item)),
          Positioned(
            right: 5,
            top: 5,
            child: inAlbum
                ? Icon(
                    CupertinoIcons.checkmark_circle_fill,
                    key: const ValueKey('in-album'),
                    size: 22,
                    color: context.resolve(CupertinoColors.systemGrey),
                  )
                : SelectionMark(selected: isSelected),
          ),
        ],
      ),
    );
  }
}
