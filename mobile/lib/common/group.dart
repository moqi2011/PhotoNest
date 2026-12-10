import 'package:material_ui/material_ui.dart';

/// iOS 设置风格的分组：小标题、圆角卡片里的若干行（行间分隔线）、说明文字
class SectionGroup extends StatelessWidget {
  const SectionGroup({super.key, this.title, this.footer, required this.children});

  final String? title;
  final String? footer;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.only(left: 16, bottom: 6),
              child: Text(title!, style: muted),
            ),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var i = 0; i < children.length; i++) ...[
                  if (i > 0) const Divider(height: 1, indent: 16),
                  children[i],
                ],
              ],
            ),
          ),
          if (footer != null)
            Padding(
              padding: const EdgeInsets.only(left: 16, right: 16, top: 6),
              child: Text(footer!, style: muted),
            ),
        ],
      ),
    );
  }
}

/// 行右侧显示的值（各种行统一字号与颜色）
TextStyle? _valueStyle(ThemeData theme) =>
    theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant);

/// 只显示信息的一行：左边标题（可带副标题），右边是值
class InfoRow extends StatelessWidget {
  const InfoRow({super.key, required this.title, this.subtitle, this.value});

  final String title;
  final String? subtitle;
  final String? value;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle!),
      trailing: value == null ? null : Text(value!, style: _valueStyle(Theme.of(context))),
    );
  }
}

/// 进入下一级页面的一行：右侧是当前值与箭头
class NavigationRow extends StatelessWidget {
  const NavigationRow({super.key, required this.title, this.value, this.leading, required this.onTap});

  final String title;
  final String? value;
  final Widget? leading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      leading: leading,
      title: Text(title),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (value != null) Text(value!, style: _valueStyle(theme)),
          const SizedBox(width: 4),
          Icon(Icons.chevron_right, color: theme.colorScheme.outline),
        ],
      ),
      onTap: onTap,
    );
  }
}

/// 执行操作的一行（iOS 习惯用主题色；危险操作用红色）
class ActionRow extends StatelessWidget {
  const ActionRow({super.key, required this.title, required this.onTap, this.destructive = false});

  final String title;
  final VoidCallback onTap;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      title: Text(title, style: TextStyle(color: destructive ? scheme.error : scheme.primary)),
      onTap: onTap,
    );
  }
}

/// 列表为空时居中显示的图标与说明
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, this.message});

  final IconData icon;
  final String title;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: theme.colorScheme.outline),
            const SizedBox(height: 12),
            Text(title, style: theme.textTheme.titleMedium),
            if (message != null) ...[
              const SizedBox(height: 6),
              Text(
                message!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
