import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';
import 'details_page.dart';

/// 备份页顶部的提醒：相册权限、上一轮的错误
List<Widget> backupNotices(
  BuildContext context,
  WidgetRef ref,
  BackupSnapshot? s,
  PhotoAuthorization? authorization, {
  bool permission = true,
  bool errors = true,
}) {
  final native = ref.read(nativeProvider);
  final notices = <Widget>[];
  switch (permission ? authorization : PhotoAuthorization.authorized) {
    case PhotoAuthorization.notDetermined:
      notices.add(
        NoticeCard(
          icon: CupertinoIcons.photo_on_rectangle,
          color: brandColor,
          text: '需要访问相册才能备份照片。',
          action: ('允许访问', () => ref.read(authorizationProvider.notifier).request()),
        ),
      );
    case PhotoAuthorization.denied || PhotoAuthorization.restricted:
      notices.add(
        NoticeCard(
          icon: CupertinoIcons.lock_fill,
          color: CupertinoColors.systemRed,
          text: '没有相册权限。请在系统设置中允许 PhotoNest 访问“所有照片”。',
          action: ('打开设置', native.library.openSettings),
        ),
      );
    case PhotoAuthorization.limited:
      notices.add(
        NoticeCard(
          icon: CupertinoIcons.photo_on_rectangle,
          color: CupertinoColors.systemOrange,
          text: '只允许访问了部分照片，只有这些照片会备份。',
          action: ('调整', native.library.presentLimitedPicker),
        ),
      );
    case PhotoAuthorization.authorized || null:
      break;
  }
  if (errors && s != null && s.lastError != null && !s.isRunning) {
    notices.add(
      NoticeCard(
        icon: CupertinoIcons.exclamationmark_triangle_fill,
        color: CupertinoColors.systemRed,
        text: s.lastError!,
        action: s.counts.failed > 0 ? ('查看失败的项目', () => openFailed(context)) : null,
      ),
    );
  }
  return notices;
}

/// 提醒卡片：彩色图标、说明文字，可带一个按钮
class NoticeCard extends StatelessWidget {
  const NoticeCard({super.key, required this.icon, required this.color, required this.text, this.action});

  final IconData icon;
  final Color color;
  final String text;
  final (String, VoidCallback)? action;

  @override
  Widget build(BuildContext context) {
    final resolved = context.resolve(color);
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 8, 20, 4),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(color: context.groupedCard, borderRadius: BorderRadius.circular(10)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: resolved, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text, style: TextStyle(fontSize: 15, color: context.label)),
                if (action != null)
                  CupertinoButton(
                    padding: const EdgeInsets.only(top: 6),
                    minimumSize: Size.zero,
                    onPressed: action!.$2,
                    child: Text(action!.$1, style: TextStyle(fontSize: 15, color: context.tint)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
