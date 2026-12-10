import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
    return Scaffold(
      appBar: AppBar(title: const Text('备份')),
      body: snapshot.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(child: Text(errorText(error))),
        data: (s) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            ..._notices(context, ref, s, authorization),
            _ProgressCard(snapshot: s, authorization: authorization),
            const SizedBox(height: 12),
            _Stats(counts: s.counts),
            if (s.uploads.isNotEmpty) ...[const SizedBox(height: 20), _UploadsCard(uploads: s.uploads)],
          ],
        ),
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
            icon: Icons.photo_library_outlined,
            color: Theme.of(context).colorScheme.primary,
            text: '需要访问相册才能备份照片。',
            action: ('允许访问', () => ref.read(authorizationProvider.notifier).request()),
          ),
        );
      case PhotoAuthorization.denied || PhotoAuthorization.restricted:
        notices.add(
          NoticeCard(
            icon: Icons.block,
            color: Colors.red,
            text: '没有相册权限。请在系统设置中允许 PhotoNest 访问“所有照片”。',
            action: ('打开设置', native.library.openSettings),
          ),
        );
      case PhotoAuthorization.limited:
        notices.add(
          NoticeCard(
            icon: Icons.photo_library_outlined,
            color: Colors.orange,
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
          icon: Icons.error_outline,
          color: Colors.red,
          text: s.lastError!,
          action: s.counts.failed > 0 ? ('查看失败的项目', () => _openFailed(context)) : null,
        ),
      );
    }
    return [
      for (final notice in notices) ...[notice, const SizedBox(height: 12)],
    ];
  }
}

class _ProgressCard extends ConsumerWidget {
  const _ProgressCard({required this.snapshot, required this.authorization});

  final BackupSnapshot snapshot;
  final PhotoAuthorization? authorization;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final s = snapshot;
    final counts = s.counts;
    final fraction = progressFraction(counts);
    final allowed = authorization == PhotoAuthorization.authorized || authorization == PhotoAuthorization.limited;
    final backup = ref.read(nativeProvider).backup;
    final muted = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  s.isRunning ? Icons.cloud_upload : Icons.cloud_done_outlined,
                  color: theme.colorScheme.primary,
                  size: 28,
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(phaseText(s), style: theme.textTheme.titleMedium)),
              ],
            ),
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: counts.total == 0 ? 0 : fraction,
                minHeight: 8,
                backgroundColor: theme.colorScheme.surfaceContainerHighest,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Text('${counts.done + counts.skipped} / ${counts.total}', style: muted),
                const Spacer(),
                Text('已备份 ${formatBytes(counts.doneBytes)}', style: muted),
              ],
            ),
            if (s.finishedAtMs != null && !s.isRunning) ...[
              const SizedBox(height: 4),
              Text('上次备份 ${formatTime(s.finishedAtMs!)}', style: theme.textTheme.bodySmall),
            ],
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: s.isRunning
                  ? OutlinedButton.icon(onPressed: backup.stop, icon: const Icon(Icons.stop), label: const Text('停止'))
                  : FilledButton.icon(
                      onPressed: allowed ? backup.start : null,
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('开始备份'),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Stats extends StatelessWidget {
  const _Stats({required this.counts});

  final BackupCounts counts;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Expanded(
          child: _Stat(label: '已备份', value: counts.done + counts.skipped, color: scheme.primary),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _Stat(label: '待备份', value: counts.pending + counts.inFlight, color: scheme.onSurface),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _Stat(
            label: '失败',
            value: counts.failed,
            color: counts.failed > 0 ? Colors.red : scheme.onSurface,
            onTap: () => _openFailed(context),
          ),
        ),
      ],
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value, required this.color, this.onTap});

  final String label;
  final int value;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
          child: Column(
            children: [
              Text(
                '$value',
                style: theme.textTheme.titleLarge?.copyWith(color: color, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 2),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(label, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                  if (onTap != null) Icon(Icons.chevron_right, size: 14, color: theme.colorScheme.outline),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _UploadsCard extends StatelessWidget {
  const _UploadsCard({required this.uploads});

  final List<UploadProgress> uploads;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Text('正在上传', style: theme.textTheme.titleSmall),
        ),
        Card(
          child: Column(
            children: [
              for (final upload in uploads)
                ListTile(
                  title: Text(upload.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: LinearProgressIndicator(
                      value: upload.chunksTotal == 0 ? null : upload.chunksDone / upload.chunksTotal,
                    ),
                  ),
                  trailing: upload.bytes == null ? null : Text(formatBytes(upload.bytes!)),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 提醒卡片，可带一个按钮
class NoticeCard extends StatelessWidget {
  const NoticeCard({super.key, required this.icon, required this.color, required this.text, this.action});

  final IconData icon;
  final Color color;
  final String text;
  final (String, VoidCallback)? action;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(14)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text),
                if (action != null)
                  TextButton(
                    onPressed: action!.$2,
                    style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
                    child: Text(action!.$1),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

void _openFailed(BuildContext context) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const FailedPage()));
