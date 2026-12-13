import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/group.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';
import 'failed_page.dart';
import 'format.dart';
import 'notices.dart';

/// 备份详情（点相册网格上方的状态打开）：进度、各状态数量、正在上传的项目、开始 / 停止
class BackupDetailsPage extends ConsumerWidget {
  const BackupDetailsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final snapshot = ref.watch(snapshotProvider);
    final authorization = ref.watch(authorizationProvider).value;
    return snapshot.when(
      loading: () => const CupertinoPageScaffold(child: Center(child: CupertinoActivityIndicator())),
      error: (error, _) => CupertinoPageScaffold(child: Center(child: Text(errorText(error)))),
      data: (s) => GroupedPage(
        title: '备份详情',
        large: false,
        children: [
          ...backupNotices(context, ref, s, authorization),
          _StatusCard(snapshot: s, authorization: authorization),
          Section(
            footer: '开着自动备份时，备份范围内的照片会在后台上传；在相册中添加的照片也会先上传。“未备份”是不在范围内、服务器上也没有的。',
            children: [
              InfoTile(title: '已备份', value: '${s.counts.done + s.counts.skipped}'),
              InfoTile(title: '等待上传', value: '${s.counts.pending + s.counts.inFlight}'),
              CupertinoListTile(
                title: const Text('失败'),
                additionalInfo: Text(
                  '${s.counts.failed}',
                  style: s.counts.failed > 0 ? TextStyle(color: context.destructive) : null,
                ),
                trailing: const CupertinoListTileChevron(),
                onTap: () => openFailed(context),
              ),
              InfoTile(title: '未备份', value: '${s.counts.notSelected}'),
            ],
          ),
          if (s.uploads.isNotEmpty)
            Section(
              header: switch (ref.watch(uploadSpeedProvider)) {
                final speed? => '正在上传 · ${formatBytes(speed.round())}/s',
                null => '正在上传',
              },
              children: [for (final upload in s.uploads) _UploadTile(upload: upload)],
            ),
        ],
      ),
    );
  }
}

void openDetails(BuildContext context) =>
    Navigator.push(context, CupertinoPageRoute<void>(builder: (_) => const BackupDetailsPage(), title: '备份详情'));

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
              Text(
                counts.selected == 0
                    ? '还没有选择照片'
                    : '选中的 ${counts.selected - counts.pending - counts.inFlight - counts.failed} / ${counts.selected}',
                style: secondary,
              ),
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
