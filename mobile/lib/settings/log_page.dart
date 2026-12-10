import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/group.dart';
import '../common/theme.dart';
import '../state.dart';

final _logProvider = FutureProvider.autoDispose<String>((ref) => ref.watch(nativeProvider).diagnostics.logText());

/// 诊断日志：原生写的备份日志（扫描、上传、错误），可以复制出来发给开发者，也可以清空
class LogPage extends ConsumerWidget {
  const LogPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final log = ref.watch(_logProvider);
    final text = log.value ?? '';
    return Scaffold(
      appBar: AppBar(
        title: const Text('诊断日志'),
        actions: [
          IconButton(tooltip: '刷新', icon: const Icon(Icons.refresh), onPressed: () => ref.invalidate(_logProvider)),
          IconButton(
            tooltip: '复制',
            icon: const Icon(Icons.copy),
            onPressed: text.isEmpty ? null : () => _copy(context, text),
          ),
          IconButton(
            tooltip: '清空',
            icon: const Icon(Icons.delete_outline),
            onPressed: text.isEmpty ? null : () => _clear(context, ref),
          ),
        ],
      ),
      body: log.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(child: Text(errorText(error))),
        data: (text) => text.isEmpty
            ? const EmptyState(icon: Icons.notes, title: '没有日志')
            // reverse：打开时停在最新的一行（日志末尾）
            : SingleChildScrollView(
                reverse: true,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                child: SelectableText(text, style: const TextStyle(fontFamily: 'monospace', fontSize: 11, height: 1.4)),
              ),
      ),
    );
  }

  Future<void> _copy(BuildContext context, String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已复制到剪贴板')));
    }
  }

  Future<void> _clear(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog.adaptive(
        title: const Text('清空诊断日志？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('清空')),
        ],
      ),
    );
    if (confirmed != true) return;
    await ref.read(nativeProvider).diagnostics.clearLog();
    ref.invalidate(_logProvider);
  }
}
