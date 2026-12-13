import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';

import 'theme.dart';

/// iOS 设置风格的分组（inset grouped）：小号灰色标题、圆角卡片、说明文字
class Section extends StatelessWidget {
  const Section({super.key, this.header, this.footer, this.leadingWidth = 0, required this.children});

  final String? header;
  final String? footer;

  /// 行首图标（含与文字的间距）的宽度；分隔线从文字的位置开始（iOS 的做法）
  final double leadingWidth;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return CupertinoListSection.insetGrouped(
      // 行的文字从卡片左边 20 处开始（CupertinoListTile 的默认内边距）
      dividerMargin: 20,
      additionalDividerMargin: leadingWidth,
      header: header == null ? null : SectionLabel(header!),
      footer: footer == null ? null : SectionLabel(footer!),
      children: children,
    );
  }
}

/// 分组的标题与说明：小号灰色，与卡片里各行的文字左对齐（iOS 的写法）
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Text(
        text,
        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w400, color: context.secondaryLabel),
      ),
    );
  }
}

/// 只显示信息的一行：右侧是值
class InfoTile extends StatelessWidget {
  const InfoTile({super.key, required this.title, this.subtitle, this.value});

  final String title;
  final String? subtitle;
  final String? value;

  @override
  Widget build(BuildContext context) {
    return CupertinoListTile(
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle!),
      additionalInfo: value == null ? null : Text(value!),
    );
  }
}

/// 进入下一级页面的一行：右侧是当前值与箭头
class NavigationTile extends StatelessWidget {
  const NavigationTile({super.key, required this.title, this.value, this.leading, required this.onTap});

  final String title;
  final String? value;
  final Widget? leading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return CupertinoListTile(
      leading: leading,
      title: Text(title),
      additionalInfo: value == null ? null : Text(value!),
      trailing: const CupertinoListTileChevron(),
      onTap: onTap,
    );
  }
}

/// 执行操作的一行：强调色文字；危险操作用红色
class ActionTile extends StatelessWidget {
  const ActionTile({super.key, required this.title, required this.onTap, this.destructive = false});

  final String title;
  final VoidCallback onTap;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    return CupertinoListTile(
      title: Text(title, style: TextStyle(color: destructive ? context.destructive : context.tint)),
      onTap: onTap,
    );
  }
}

/// 开关的一行
class SwitchTile extends StatelessWidget {
  const SwitchTile({super.key, required this.title, required this.value, required this.onChanged});

  final String title;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return CupertinoListTile(
      title: Text(title),
      trailing: CupertinoSwitch(value: value, onChanged: onChanged),
      onTap: () => onChanged(!value),
    );
  }
}

/// 页面骨架：导航栏 + 可滚动内容（分组背景色）。标签页用大标题，下一级页面用居中的小标题。
class GroupedPage extends StatelessWidget {
  const GroupedPage({super.key, required this.title, this.large = true, this.trailing, required this.children});

  final String title;
  final bool large;
  final Widget? trailing;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    if (!large) {
      return CupertinoPageScaffold(
        navigationBar: CupertinoNavigationBar(middle: Text(title), trailing: trailing),
        child: ListView(children: [...children, const SizedBox(height: 24)]),
      );
    }
    return CupertinoPageScaffold(
      child: CustomScrollView(
        slivers: [
          CupertinoSliverNavigationBar(largeTitle: Text(title), trailing: trailing),
          SliverSafeArea(
            top: false,
            sliver: SliverList(delegate: SliverChildListDelegate([...children, const SizedBox(height: 24)])),
          ),
        ],
      ),
    );
  }
}

/// 列表为空时居中显示的图标与说明（iOS 的 ContentUnavailableView）
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, this.message});

  final IconData icon;
  final String title;
  final String? message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 52, color: context.tertiaryLabel),
            const SizedBox(height: 12),
            Text(
              title,
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: context.label),
            ),
            if (message != null) ...[
              const SizedBox(height: 6),
              Text(
                message!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 15, color: context.secondaryLabel),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// iOS 风格的细进度条
class ProgressBar extends StatelessWidget {
  const ProgressBar({super.key, required this.value, this.height = 6});

  /// 0~1
  final double value;
  final double height;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(height / 2),
      child: SizedBox(
        height: height,
        width: double.infinity,
        // 底槽铺满整行，已完成的部分从左边开始
        child: ColoredBox(
          color: context.resolve(CupertinoColors.systemFill),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: FractionallySizedBox(
              widthFactor: value.clamp(0.0, 1.0),
              heightFactor: 1,
              child: ColoredBox(color: context.tint),
            ),
          ),
        ),
      ),
    );
  }
}

/// 底部弹出的确认（操作表）：返回是否确认
Future<bool> confirmAction(
  BuildContext context, {
  required String title,
  String? message,
  required String action,
  bool destructive = true,
}) async {
  final confirmed = await showCupertinoModalPopup<bool>(
    context: context,
    builder: (context) => CupertinoActionSheet(
      title: Text(title),
      message: message == null ? null : Text(message),
      actions: [
        CupertinoActionSheetAction(
          isDestructiveAction: destructive,
          onPressed: () => Navigator.pop(context, true),
          child: Text(action),
        ),
      ],
      cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
    ),
  );
  return confirmed ?? false;
}

/// 屏幕下方带“撤销”的提示条，4 秒后消失
void showUndoBar(BuildContext context, String text, Future<void> Function() onUndo) {
  final overlay = Overlay.of(context, rootOverlay: true);
  late final OverlayEntry entry;
  var removed = false;
  void remove() {
    if (removed) return;
    removed = true;
    entry.remove();
  }

  entry = OverlayEntry(
    builder: (context) => Positioned(
      left: 16,
      right: 16,
      bottom: MediaQuery.paddingOf(context).bottom + 64,
      child: Container(
        key: const ValueKey('undo-bar'),
        padding: const EdgeInsets.only(left: 16),
        decoration: BoxDecoration(color: const Color(0xEE2C2C2E), borderRadius: BorderRadius.circular(12)),
        child: Row(
          children: [
            Expanded(
              child: Text(text, style: const TextStyle(color: CupertinoColors.white, fontSize: 15)),
            ),
            CupertinoButton(
              key: const ValueKey('undo'),
              onPressed: () async {
                remove();
                await onUndo();
              },
              child: const Text('撤销'),
            ),
          ],
        ),
      ),
    ),
  );
  overlay.insert(entry);
  Timer(const Duration(seconds: 4), remove);
}

/// 短暂的提示（iOS 的 HUD 风格，屏幕中间圆角块，1.5 秒后消失）
void showToast(BuildContext context, String text, {IconData icon = CupertinoIcons.checkmark_alt}) {
  final overlay = Overlay.of(context, rootOverlay: true);
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (context) => Center(
      child: IgnorePointer(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 240),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          decoration: BoxDecoration(
            color: CupertinoColors.darkBackgroundGray.withValues(alpha: 0.88),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: CupertinoColors.white, size: 32),
              const SizedBox(height: 8),
              Text(
                text,
                textAlign: TextAlign.center,
                style: const TextStyle(color: CupertinoColors.white, fontSize: 15, decoration: TextDecoration.none),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  overlay.insert(entry);
  Timer(const Duration(milliseconds: 1500), entry.remove);
}
