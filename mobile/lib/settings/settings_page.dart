import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backup/details_page.dart';
import '../backup/format.dart';
import '../common/group.dart';
import '../common/theme.dart';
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
    return GroupedPage(
      title: '设置',
      children: [
        if (session != null)
          Section(
            header: '账号',
            children: [
              InfoTile(title: '用户名', value: session.username),
              InfoTile(
                title: '服务器',
                subtitle: session.serverUrl,
                value: session.serverUrl == session.wanUrl ? '外网' : '内网',
              ),
            ],
          ),
        if (settings != null)
          Section(
            header: '备份',
            footer: settings.autoBackup
                ? '备份范围内的照片（包括以后新拍的）会自动上传。范围外的照片也可以在相册中手动添加，添加时上传。“仅在 Wi-Fi 下备份”关闭后会使用蜂窝数据。'
                : '只上传在相册中手动添加的照片。打开 App 时会继续上传没传完的，并核对哪些照片服务器上已有。“仅在 Wi-Fi 下备份”关闭后会使用蜂窝数据。',
            children: [
              SwitchTile(
                title: '自动备份',
                value: settings.autoBackup,
                onChanged: (v) => controller.change((s) => s.autoBackup = v),
              ),
              if (settings.autoBackup) _ScopeTile(scope: settings.scope),
              SwitchTile(
                title: '仅在 Wi-Fi 下备份',
                value: settings.wifiOnly,
                onChanged: (v) => controller.change((s) => s.wifiOnly = v),
              ),
              SwitchTile(
                title: '仅在充电时备份',
                value: settings.chargingOnly,
                onChanged: (v) => controller.change((s) => s.chargingOnly = v),
              ),
              SwitchTile(
                title: '低电量模式下暂停',
                value: settings.pauseOnLowPower,
                onChanged: (v) => controller.change((s) => s.pauseOnLowPower = v),
              ),
              SwitchTile(
                title: '备份时屏幕常亮',
                value: settings.keepScreenOn,
                onChanged: (v) => controller.change((s) => s.keepScreenOn = v),
              ),
            ],
          ),
        if (authorization != null)
          Section(
            header: '相册',
            children: [
              InfoTile(title: '访问权限', value: authorizationText(authorization)),
              if (authorization == PhotoAuthorization.limited)
                ActionTile(title: '调整可访问的照片', onTap: native.library.presentLimitedPicker),
              ActionTile(title: '在系统设置中修改', onTap: native.library.openSettings),
            ],
          ),
        Section(
          header: '诊断',
          footer: '“重新核对”会清空本机的备份记录，再与服务器逐一核对；已备份的照片不会重复上传。',
          children: [
            NavigationTile(title: '失败的项目', value: '$failed', onTap: () => openFailed(context)),
            NavigationTile(
              title: '诊断日志',
              onTap: () => Navigator.push(context, CupertinoPageRoute<void>(builder: (_) => const LogPage())),
            ),
            ActionTile(title: '重新核对全部照片', onTap: () => _confirmReset(context, ref)),
          ],
        ),
        Section(
          children: [ActionTile(title: '退出登录', destructive: true, onTap: () => _confirmLogout(context, ref))],
        ),
        if (version != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'PhotoNest $version',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: context.secondaryLabel),
            ),
          ),
      ],
    );
  }

  Future<void> _confirmReset(BuildContext context, WidgetRef ref) async {
    final confirmed = await confirmAction(
      context,
      title: '重新核对全部照片？',
      message: '会清空本机的备份记录，然后重新扫描相册、与服务器核对。照片很多时需要一些时间。',
      action: '重新核对',
    );
    if (!confirmed) return;
    final backup = ref.read(nativeProvider).backup;
    await backup.resetLocalRecords();
    await backup.start();
  }

  Future<void> _confirmLogout(BuildContext context, WidgetRef ref) async {
    final confirmed = await confirmAction(
      context,
      title: '退出登录？',
      message: '会停止备份并清除本机的备份记录。服务器上的照片不受影响，重新登录后很快就能核对完。',
      action: '退出登录',
    );
    if (confirmed) await ref.read(sessionProvider.notifier).logout();
  }
}

/// 备份范围：选了一个相簿时显示它的名字，要读一次相簿列表
class _ScopeTile extends ConsumerWidget {
  const _ScopeTile({required this.scope});

  final BackupScopeData scope;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albums = !scope.allPhotos && scope.albumIds.length == 1 ? ref.watch(albumsProvider).value : null;
    return NavigationTile(
      title: '备份范围',
      value: scopeText(scope, albums),
      onTap: () => Navigator.push(context, CupertinoPageRoute<void>(builder: (_) => ScopePage(initial: scope))),
    );
  }
}
