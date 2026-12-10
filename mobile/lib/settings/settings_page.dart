import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backup/failed_page.dart';
import '../backup/format.dart';
import '../common/group.dart';
import '../native/bridge.dart';
import '../state.dart';
import 'log_page.dart';
import 'scope_page.dart';

final _versionProvider = FutureProvider<String>((ref) => ref.watch(nativeProvider).diagnostics.appVersion());

/// 设置：账号与服务器、备份范围与开关、相册权限、诊断（失败列表、日志、重新核对）、退出登录、版本。
class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider).value;
    final settings = ref.watch(settingsProvider).value;
    final version = ref.watch(_versionProvider).value;
    final authorization = ref.watch(authorizationProvider).value;
    final failed = ref.watch(snapshotProvider.select((s) => s.value?.counts.failed ?? 0));
    final native = ref.read(nativeProvider);
    final controller = ref.read(settingsProvider.notifier);
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (session != null)
            SectionGroup(
              title: '账号',
              children: [
                InfoRow(title: '用户名', value: session.username),
                InfoRow(
                  title: '服务器',
                  subtitle: session.serverUrl,
                  value: session.serverUrl == session.wanUrl ? '外网' : '内网',
                ),
              ],
            ),
          if (settings != null)
            SectionGroup(
              title: '备份',
              footer: '“仅在 Wi-Fi 下备份”关闭后会使用蜂窝数据。首次备份照片较多时，建议打开“屏幕常亮”并接上电源。',
              children: [
                _ScopeRow(scope: settings.scope),
                _toggle('打开 App 时自动备份', settings.autoBackup, (v) => controller.change((s) => s.autoBackup = v)),
                _toggle('仅在 Wi-Fi 下备份', settings.wifiOnly, (v) => controller.change((s) => s.wifiOnly = v)),
                _toggle('仅在充电时备份', settings.chargingOnly, (v) => controller.change((s) => s.chargingOnly = v)),
                _toggle('低电量模式下暂停', settings.pauseOnLowPower, (v) => controller.change((s) => s.pauseOnLowPower = v)),
                _toggle('备份时屏幕常亮', settings.keepScreenOn, (v) => controller.change((s) => s.keepScreenOn = v)),
              ],
            ),
          if (authorization != null)
            SectionGroup(
              title: '相册',
              children: [
                InfoRow(title: '访问权限', value: authorizationText(authorization)),
                if (authorization == PhotoAuthorization.limited)
                  ActionRow(title: '调整可访问的照片', onTap: native.library.presentLimitedPicker),
                ActionRow(title: '在系统设置中修改', onTap: native.library.openSettings),
              ],
            ),
          SectionGroup(
            title: '诊断',
            footer: '“重新核对”会清空本机的备份记录，再与服务器逐一核对；已备份的照片不会重复上传。',
            children: [
              NavigationRow(title: '失败的项目', value: '$failed', onTap: () => _push(context, const FailedPage())),
              NavigationRow(title: '诊断日志', onTap: () => _push(context, const LogPage())),
              ActionRow(title: '重新核对全部照片', onTap: () => _confirmReset(context, ref)),
            ],
          ),
          SectionGroup(
            children: [ActionRow(title: '退出登录', destructive: true, onTap: () => _confirmLogout(context, ref))],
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

  Future<void> _confirmReset(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog.adaptive(
        title: const Text('重新核对全部照片？'),
        content: const Text('会清空本机的备份记录，然后重新扫描相册、与服务器核对。照片很多时需要一些时间。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('重新核对')),
        ],
      ),
    );
    if (confirmed != true) return;
    final backup = ref.read(nativeProvider).backup;
    await backup.resetLocalRecords();
    await backup.start();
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

void _push(BuildContext context, Widget page) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));

/// 备份范围：选了一个相簿时显示它的名字，要读一次相簿列表
class _ScopeRow extends ConsumerWidget {
  const _ScopeRow({required this.scope});

  final BackupScopeData scope;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albums = !scope.allPhotos && scope.albumIds.length == 1 ? ref.watch(albumsProvider).value : null;
    return NavigationRow(
      title: '备份范围',
      value: scopeText(scope, albums),
      onTap: () => _push(context, ScopePage(initial: scope)),
    );
  }
}
