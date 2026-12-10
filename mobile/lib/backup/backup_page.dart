import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/group.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';
import 'details_page.dart';
import 'format.dart';
import 'notices.dart';

/// 备份页：本机相册（备份范围内的照片与视频）的网格，每项显示备份状态。上方一行简短状态，点开是详情。
/// 照片默认都会自动备份；点“选择”多选后可以“立即备份”或“不备份”。
class BackupPage extends ConsumerStatefulWidget {
  const BackupPage({super.key});

  @override
  ConsumerState<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends ConsumerState<BackupPage> {
  /// null 表示不在选择模式
  Set<String>? _selected;

  /// 选中项的状态（决定工具栏显示“不备份”还是“恢复备份”）
  final _selectedStates = <String, ItemBackupState>{};

  void _toggle(GridItem item) {
    setState(() {
      final selected = _selected!;
      if (selected.remove(item.id)) {
        _selectedStates.remove(item.id);
      } else {
        selected.add(item.id);
        _selectedStates[item.id] = item.state;
      }
    });
  }

  void _setSelecting(bool selecting) {
    setState(() {
      _selected = selecting ? <String>{} : null;
      _selectedStates.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = ref.watch(snapshotProvider);
    final authorization = ref.watch(authorizationProvider).value;
    final first = ref.watch(gridPageProvider(0));
    final total = first.value?.total ?? 0;
    final selected = _selected;
    return CupertinoPageScaffold(
      child: Stack(
        children: [
          CustomScrollView(
            slivers: [
              CupertinoSliverNavigationBar(
                largeTitle: const Text('备份'),
                trailing: total == 0
                    ? null
                    : CupertinoButton(
                        padding: EdgeInsets.zero,
                        onPressed: () => _setSelecting(selected == null),
                        child: Text(selected == null ? '选择' : '取消'),
                      ),
              ),
              if (snapshot.value case final s?)
                SliverToBoxAdapter(
                  child: Column(
                    children: [
                      ...backupNotices(context, ref, s, authorization),
                      _StatusLine(snapshot: s),
                    ],
                  ),
                ),
              if (first.hasValue && total == 0)
                SliverFillRemaining(hasScrollBody: false, child: _emptyState(snapshot.value, authorization))
              else
                SliverPadding(
                  padding: const EdgeInsets.only(top: 4),
                  sliver: SliverGrid.builder(
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 100,
                      mainAxisSpacing: 2,
                      crossAxisSpacing: 2,
                    ),
                    itemCount: total,
                    itemBuilder: (context, index) => _GridCell(
                      index: index,
                      selected: selected,
                      onTap: (item) => selected == null ? _showItem(item) : _toggle(item),
                      onLongPress: (item) {
                        if (_selected == null) _setSelecting(true);
                        if (!_selected!.contains(item.id)) _toggle(item);
                      },
                    ),
                  ),
                ),
              // 给底部工具栏留出位置
              SliverToBoxAdapter(child: SizedBox(height: selected == null ? 8 : 64)),
            ],
          ),
          if (selected != null) Positioned(left: 0, right: 0, bottom: 0, child: _toolbar(context, selected)),
        ],
      ),
    );
  }

  Widget _emptyState(BackupSnapshot? s, PhotoAuthorization? authorization) {
    final allowed = authorization == PhotoAuthorization.authorized || authorization == PhotoAuthorization.limited;
    if (!allowed) {
      return const EmptyState(
        icon: CupertinoIcons.photo_on_rectangle,
        title: '还没有照片',
        message: '允许访问相册后，这里显示要备份的照片与视频。',
      );
    }
    if (s?.isRunning ?? false) return const EmptyState(icon: CupertinoIcons.photo_on_rectangle, title: '正在扫描相册…');
    return const EmptyState(
      icon: CupertinoIcons.photo_on_rectangle,
      title: '还没有扫描相册',
      message: '开始备份后，这里显示备份范围内的照片与视频。',
    );
  }

  Widget _toolbar(BuildContext context, Set<String> selected) {
    final enabled = selected.isNotEmpty;
    final allExcluded = enabled && _selectedStates.values.every((s) => s == ItemBackupState.excluded);
    return Container(
      decoration: BoxDecoration(
        color: CupertinoTheme.of(context).barBackgroundColor,
        border: Border(top: BorderSide(color: context.resolve(CupertinoColors.separator), width: 0)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 50,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              CupertinoButton(onPressed: enabled ? () => _backUpNow(selected) : null, child: const Text('立即备份')),
              Text(
                enabled ? '已选择 ${selected.length} 项' : '选择项目',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: context.label),
              ),
              CupertinoButton(
                onPressed: enabled ? () => _setExcluded(selected, !allExcluded) : null,
                child: Text(allExcluded ? '恢复备份' : '不备份'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _backUpNow(Set<String> ids) async {
    final count = await ref.read(nativeProvider).backup.backUpNow(ids.toList());
    if (!mounted) return;
    _setSelecting(false);
    showToast(context, count == 0 ? '选中的照片都已备份' : '$count 项已排到最前面', icon: CupertinoIcons.arrow_up_circle);
  }

  Future<void> _setExcluded(Set<String> ids, bool excluded) async {
    if (excluded) {
      final confirmed = await confirmAction(
        context,
        title: '不备份选中的 ${ids.length} 项？',
        message: '还没备份的以后不会再自动备份；已经备份到服务器上的不受影响。',
        action: '不备份',
        destructive: true,
      );
      if (!confirmed || !mounted) return;
    }
    final changed = await ref.read(nativeProvider).backup.setExcluded(ids.toList(), excluded);
    if (!mounted) return;
    _setSelecting(false);
    final text = switch ((excluded, changed)) {
      (true, 0) => '选中的照片都已备份',
      (true, _) => '$changed 项不再备份',
      (false, _) => '已恢复备份',
    };
    showToast(context, text, icon: CupertinoIcons.checkmark_alt);
  }

  /// 点一项：显示它的状态，可以单独“立即备份”“不备份”
  Future<void> _showItem(GridItem item) async {
    final backup = ref.read(nativeProvider).backup;
    final lines = [
      itemStateText(item.state),
      if (item.error != null) item.error!,
      if (item.createdAtMs != null) '拍摄于 ${formatTime(item.createdAtMs!)}',
    ];
    final excluded = item.state == ItemBackupState.excluded;
    final failed = item.state == ItemBackupState.failed;
    final canBackUp = item.state == ItemBackupState.pending || failed || excluded;
    final canExclude = !excluded && item.state != ItemBackupState.done && item.state != ItemBackupState.skipped;
    final choice = await showCupertinoModalPopup<String>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        message: Text(lines.join('\n')),
        actions: [
          if (canBackUp)
            CupertinoActionSheetAction(
              onPressed: () => Navigator.pop(context, 'now'),
              child: Text(failed ? '立即重试' : '立即备份'),
            ),
          if (canExclude)
            CupertinoActionSheetAction(
              isDestructiveAction: true,
              onPressed: () => Navigator.pop(context, 'exclude'),
              child: const Text('不备份'),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context), child: const Text('取消')),
      ),
    );
    switch (choice) {
      case 'now':
        await backup.backUpNow([item.id]);
      case 'exclude':
        await backup.setExcluded([item.id], true);
    }
  }
}

/// 网格上方的一行状态：在做什么、剩余多少；正在备份时可以停止。点开是详情。
class _StatusLine extends ConsumerWidget {
  const _StatusLine({required this.snapshot});

  final BackupSnapshot snapshot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = snapshot;
    final c = s.counts;
    final allDone = c.total > 0 && c.pending + c.inFlight + c.failed == 0;
    final details = statusDetails(c);
    final backup = ref.read(nativeProvider).backup;
    final allowed = switch (ref.watch(authorizationProvider).value) {
      PhotoAuthorization.authorized || PhotoAuthorization.limited => true,
      _ => false,
    };
    final IconData icon;
    final Color color;
    if (allDone) {
      (icon, color) = (CupertinoIcons.checkmark_alt_circle_fill, context.resolve(CupertinoColors.systemGreen));
    } else if (c.failed > 0) {
      (icon, color) = (CupertinoIcons.exclamationmark_circle_fill, context.destructive);
    } else {
      (icon, color) = (CupertinoIcons.cloud_upload, context.secondaryLabel);
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => openDetails(context),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 6),
        child: SizedBox(
          height: 32,
          child: Row(
            children: [
              SizedBox(
                width: 22,
                child: s.isRunning ? const CupertinoActivityIndicator(radius: 8) : Icon(icon, size: 20, color: color),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: phaseText(s),
                        style: TextStyle(color: context.label),
                      ),
                      if (details.isNotEmpty) TextSpan(text: '  $details'),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, color: context.secondaryLabel),
                ),
              ),
              if (s.isRunning)
                _SmallButton('停止', backup.stop)
              else if (allowed && !allDone && c.total > 0)
                _SmallButton('开始', backup.start),
              Icon(CupertinoIcons.chevron_forward, size: 14, color: context.tertiaryLabel),
            ],
          ),
        ),
      ),
    );
  }
}

class _SmallButton extends StatelessWidget {
  const _SmallButton(this.text, this.onPressed);

  final String text;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => CupertinoButton(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    minimumSize: const Size(0, 32),
    onPressed: onPressed,
    child: Text(text, style: const TextStyle(fontSize: 15)),
  );
}

/// 网格的一格：缩略图、备份状态角标；选择模式下显示勾选
class _GridCell extends ConsumerWidget {
  const _GridCell({required this.index, required this.selected, required this.onTap, required this.onLongPress});

  final int index;
  final Set<String>? selected;
  final void Function(GridItem) onTap;
  final void Function(GridItem) onLongPress;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final page = ref.watch(gridPageProvider(index ~/ gridPageSize)).value;
    final offset = index % gridPageSize;
    final item = page != null && offset < page.items.length ? page.items[offset] : null;
    final placeholder = ColoredBox(color: context.resolve(CupertinoColors.systemGrey5));
    if (item == null) return placeholder;
    final bytes = ref.watch(thumbnailProvider(item.id)).value;
    final isSelected = selected?.contains(item.id) ?? false;
    return GestureDetector(
      onTap: () => onTap(item),
      onLongPress: () => onLongPress(item),
      child: Stack(
        key: ValueKey(item.id),
        fit: StackFit.expand,
        children: [
          if (bytes == null) placeholder else _Thumbnail(bytes),
          // 不备份的淡化
          if (item.state == ItemBackupState.excluded) const ColoredBox(color: Color(0x99FFFFFF)),
          if (item.mediaType == 'video')
            const Positioned(left: 5, bottom: 4, child: _Shadowed(CupertinoIcons.videocam_fill, size: 16)),
          Positioned(right: 4, bottom: 4, child: _StateBadge(item)),
          if (isSelected) const ColoredBox(color: Color(0x40FFFFFF)),
          if (selected != null) Positioned(right: 5, top: 5, child: _SelectionMark(selected: isSelected)),
        ],
      ),
    );
  }
}

class _Thumbnail extends StatelessWidget {
  const _Thumbnail(this.bytes);

  final Uint8List bytes;

  @override
  Widget build(BuildContext context) => Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true);
}

/// 备份状态角标：已备份 ✓、待备份 云、上传中 进度环、失败 !、服务端已删除 ⊘、不备份 眼睛
class _StateBadge extends ConsumerWidget {
  const _StateBadge(this.item);

  final GridItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    switch (item.state) {
      case ItemBackupState.done:
        return const _Shadowed(CupertinoIcons.checkmark_alt_circle_fill, size: 17);
      case ItemBackupState.pending:
        return const _Shadowed(CupertinoIcons.cloud_upload, size: 17);
      case ItemBackupState.inFlight:
        final progress = ref.watch(uploadProgressProvider.select((p) => p[item.id]));
        return Container(
          width: 20,
          height: 20,
          padding: const EdgeInsets.all(3),
          decoration: const BoxDecoration(color: Color(0x80000000), shape: BoxShape.circle),
          child: progress == null
              ? const CupertinoActivityIndicator(radius: 6, color: CupertinoColors.white)
              : CustomPaint(painter: _RingPainter(progress)),
        );
      case ItemBackupState.failed:
        return Container(
          decoration: const BoxDecoration(color: CupertinoColors.white, shape: BoxShape.circle),
          child: const Icon(CupertinoIcons.exclamationmark_circle_fill, size: 18, color: CupertinoColors.systemRed),
        );
      case ItemBackupState.skipped:
        return const _Shadowed(CupertinoIcons.slash_circle, size: 17);
      case ItemBackupState.excluded:
        return const Icon(CupertinoIcons.eye_slash_fill, size: 17, color: CupertinoColors.systemGrey);
    }
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.value);

  final double value;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(1);
    final paint = Paint()
      ..color = const Color(0x55FFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawArc(rect, 0, 6.2832, false, paint);
    canvas.drawArc(rect, -1.5708, 6.2832 * value.clamp(0.03, 1.0), false, paint..color = CupertinoColors.white);
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.value != value;
}

/// 白色图标加阴影，在任何照片上都看得清
class _Shadowed extends StatelessWidget {
  const _Shadowed(this.icon, {required this.size});

  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) => Icon(
    icon,
    size: size,
    color: CupertinoColors.white,
    shadows: const [Shadow(color: Color(0x99000000), blurRadius: 3)],
  );
}

class _SelectionMark extends StatelessWidget {
  const _SelectionMark({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? context.tint : const Color(0x33000000),
        border: Border.all(color: CupertinoColors.white, width: 1.5),
      ),
      child: selected ? const Icon(CupertinoIcons.checkmark, size: 13, color: CupertinoColors.white) : null,
    );
  }
}
