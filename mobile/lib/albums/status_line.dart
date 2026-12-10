import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backup/details_page.dart';
import '../backup/format.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';

/// 相册列表上方的一行状态：在做什么、剩余多少；正在备份时可以停止。点开是详情。
class StatusLine extends ConsumerWidget {
  const StatusLine({super.key, required this.snapshot});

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
    if (allDone && (c.selected > 0 || c.notSelected == 0)) {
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
              else if (allowed && !allDone)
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
