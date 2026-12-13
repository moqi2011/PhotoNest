import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/group.dart';
import '../common/theme.dart';
import '../state.dart';

final _logProvider = FutureProvider.autoDispose<String>((ref) => ref.watch(nativeProvider).diagnostics.logText());

/// 诊断日志：原生写的备份日志（扫描、上传、错误），可以分享日志文件或复制出来发给开发者，也可以清空
class LogPage extends ConsumerWidget {
  const LogPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final log = ref.watch(_logProvider);
    final text = log.value ?? '';
    return CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(
        middle: const Text('诊断日志'),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: () => _menu(context, ref, text),
          child: const Icon(CupertinoIcons.ellipsis_circle, semanticLabel: '更多'),
        ),
      ),
      child: log.when(
        loading: () => const Center(child: CupertinoActivityIndicator()),
        error: (error, _) => Center(child: Text(errorText(error))),
        data: (text) => text.isEmpty
            ? const EmptyState(icon: CupertinoIcons.doc_text, title: '没有日志')
            // reverse：打开时停在最新的一行（日志末尾）
            : SafeArea(
                child: SingleChildScrollView(
                  reverse: true,
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  // 可以长按选中一段复制
                  child: SelectableRegion(
                    selectionControls: cupertinoTextSelectionHandleControls,
                    contextMenuBuilder: (context, state) => CupertinoAdaptiveTextSelectionToolbar.buttonItems(
                      anchors: state.contextMenuAnchors,
                      buttonItems: state.contextMenuButtonItems,
                    ),
                    child: Text(
                      text,
                      style: TextStyle(fontFamily: 'monospace', fontSize: 11, height: 1.4, color: context.label),
                    ),
                  ),
                ),
              ),
      ),
    );
  }

  /// 右上角菜单：分享、复制、刷新、清空
  Future<void> _menu(BuildContext context, WidgetRef ref, String text) async {
    final choice = await showCupertinoModalPopup<String>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        actions: [
          if (text.isNotEmpty)
            CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, 'share'), child: const Text('分享日志文件…')),
          if (text.isNotEmpty)
            CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, 'copy'), child: const Text('复制全部')),
          CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, 'refresh'), child: const Text('刷新')),
          if (text.isNotEmpty)
            CupertinoActionSheetAction(
              isDestructiveAction: true,
              onPressed: () => Navigator.pop(context, 'clear'),
              child: const Text('清空日志'),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context), child: const Text('取消')),
      ),
    );
    if (!context.mounted) return;
    switch (choice) {
      case 'copy':
        await Clipboard.setData(ClipboardData(text: text));
        if (context.mounted) showToast(context, '已复制');
      case 'share':
        try {
          await ref.read(nativeProvider).diagnostics.shareLog();
        } catch (error) {
          if (context.mounted) showToast(context, '无法分享：${errorText(error)}', icon: CupertinoIcons.xmark);
        }
      case 'refresh':
        ref.invalidate(_logProvider);
      case 'clear':
        await ref.read(nativeProvider).diagnostics.clearLog();
        ref.invalidate(_logProvider);
    }
  }
}
