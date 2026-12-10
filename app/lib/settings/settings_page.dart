import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state.dart';

final _versionProvider = FutureProvider<String>((ref) => ref.watch(nativeProvider).diagnostics.appVersion());

/// 设置：账号与服务器、备份开关、退出登录、版本。备份范围、失败列表、诊断日志在第 2 步加上（文档 07）。
class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider).value;
    final settings = ref.watch(settingsProvider).value;
    final version = ref.watch(_versionProvider).value;
    final controller = ref.read(settingsProvider.notifier);
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (session != null)
            _Group(
              title: '账号',
              children: [
                ListTile(title: const Text('用户名'), trailing: Text(session.username)),
                ListTile(
                  title: const Text('服务器'),
                  subtitle: Text(session.serverUrl),
                  trailing: Text(session.serverUrl == session.wanUrl ? '外网' : '内网'),
                ),
              ],
            ),
          if (settings != null)
            _Group(
              title: '备份',
              footer: '“仅在 Wi-Fi 下备份”关闭后会使用蜂窝数据。',
              children: [
                _toggle('打开 App 时自动备份', settings.autoBackup, (v) => controller.change((s) => s.autoBackup = v)),
                _toggle('仅在 Wi-Fi 下备份', settings.wifiOnly, (v) => controller.change((s) => s.wifiOnly = v)),
                _toggle('仅在充电时备份', settings.chargingOnly, (v) => controller.change((s) => s.chargingOnly = v)),
                _toggle('低电量模式下暂停', settings.pauseOnLowPower, (v) => controller.change((s) => s.pauseOnLowPower = v)),
                _toggle('备份时屏幕常亮', settings.keepScreenOn, (v) => controller.change((s) => s.keepScreenOn = v)),
              ],
            ),
          _Group(
            children: [
              ListTile(
                title: Text('退出登录', style: TextStyle(color: Theme.of(context).colorScheme.error)),
                onTap: () => _confirmLogout(context, ref),
              ),
            ],
          ),
          if (version != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'PhotoNest $version',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }

  Widget _toggle(String title, bool value, ValueChanged<bool> onChanged) {
    return SwitchListTile.adaptive(title: Text(title), value: value, onChanged: onChanged);
  }

  Future<void> _confirmLogout(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog.adaptive(
        title: const Text('退出登录？'),
        content: const Text('会停止备份并清除本机的备份记录。服务器上的照片不受影响，重新登录后很快就能核对完。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('退出登录')),
        ],
      ),
    );
    if (confirmed == true) await ref.read(sessionProvider.notifier).logout();
  }
}

class _Group extends StatelessWidget {
  const _Group({this.title, this.footer, required this.children});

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
