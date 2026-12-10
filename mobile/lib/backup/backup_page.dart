import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/group.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';
import 'failed_page.dart';
import 'format.dart';

/// 备份页：提醒、进度、各状态数量、正在上传的项目、开始 / 停止。备份本身在原生进行，这里只显示和发指令。
class BackupPage extends ConsumerWidget {
  const BackupPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final snapshot = ref.watch(snapshotProvider);
    final authorization = ref.watch(authorizationProvider).value;
    return snapshot.when(
      loading: () => const CupertinoPageScaffold(child: Center(child: CupertinoActivityIndicator())),
      error: (error, _) => CupertinoPageScaffold(child: Center(child: Text(errorText(error)))),
      data: (s) => GroupedPage(
        title: '备份',
        children: [
          ..._notices(context, ref, s, authorization),
          _StatusCard(snapshot: s, authorization: authorization),
          Section(
            children: [
              InfoTile(title: '已备份', value: '${s.counts.done + s.counts.skipped}'),
              InfoTile(title: '待备份', value: '${s.counts.pending + s.counts.inFlight}'),
              CupertinoListTile(
                title: const Text('失败'),
                additionalInfo: Text(
                  '${s.counts.failed}',
                  style: s.counts.failed > 0 ? TextStyle(color: context.destructive) : null,
                ),
                trailing: const CupertinoListTileChevron(),
                onTap: () => openFailed(context),
              ),
            ],
          ),
          if (s.uploads.isNotEmpty)
            Section(
              header: '正在上传',
              children: [for (final upload in s.uploads) _UploadTile(upload: upload)],
            ),
        ],
      ),
    );
  }

  List<Widget> _notices(BuildContext context, WidgetRef ref, BackupSnapshot s, PhotoAuthorization? authorization) {
    final native = ref.read(nativeProvider);
    final notices = <Widget>[];
    switch (authorization) {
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
    if (s.lastError != null && !s.isRunning) {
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
}

void openFailed(BuildContext context) =>
    Navigator.push(context, CupertinoPageRoute<void>(builder: (_) => const FailedPage(), title: '失败的项目'));

/// 状态卡片：当前在做什么、总进度、开始 / 停止
class _StatusCard extends ConsumerWidget {
  const _StatusCard({required this.snapshot, required this.authorization});

  final BackupSnapshot snapshot;
  final PhotoAuthorization? authorization;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = snapshot;
    final counts = s.counts;
    final allowed = authorization == PhotoAuthorization.authorized || authorization == PhotoAuthorization.limited;
    final backup = ref.read(nativeProvider).backup;
    final secondary = TextStyle(fontSize: 13, color: context.secondaryLabel);
    final done = counts.total > 0 && counts.pending + counts.inFlight + counts.failed == 0 && !s.isRunning;
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (s.isRunning)
                const CupertinoActivityIndicator(radius: 11)
              else
                Icon(
                  done ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.cloud_upload,
                  color: done ? context.resolve(CupertinoColors.systemGreen) : context.tint,
                  size: 26,
                ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  phaseText(s),
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: context.label),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          ProgressBar(value: progressFraction(counts)),
          const SizedBox(height: 8),
          Row(
            children: [
              Text('${counts.done + counts.skipped} / ${counts.total}', style: secondary),
              const Spacer(),
              Text('已备份 ${formatBytes(counts.doneBytes)}', style: secondary),
            ],
          ),
          if (s.finishedAtMs != null && !s.isRunning) ...[
            const SizedBox(height: 2),
            Text('上次备份 ${formatTime(s.finishedAtMs!)}', style: secondary),
          ],
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: s.isRunning
                ? CupertinoButton.tinted(onPressed: backup.stop, child: const Text('停止'))
                : CupertinoButton.filled(onPressed: allowed ? backup.start : null, child: const Text('开始备份')),
          ),
        ],
      ),
    );
  }
}

class _UploadTile extends StatelessWidget {
  const _UploadTile({required this.upload});

  final UploadProgress upload;

  @override
  Widget build(BuildContext context) {
    return CupertinoListTile(
      title: Text(upload.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 6, right: 8),
        child: ProgressBar(value: upload.chunksTotal == 0 ? 0 : upload.chunksDone / upload.chunksTotal, height: 4),
      ),
      additionalInfo: upload.bytes == null ? null : Text(formatBytes(upload.bytes!)),
    );
  }
}

/// 与分组列表对齐的圆角卡片
class _Card extends StatelessWidget {
  const _Card({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: context.groupedCard, borderRadius: BorderRadius.circular(10)),
      child: child,
    );
  }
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
