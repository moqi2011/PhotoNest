import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/group.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';
import 'format.dart';

/// 失败列表（B-12）：每项的原因与下次自动重试时间，可以立即重试全部
class FailedPage extends ConsumerWidget {
  const FailedPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(failedItemsProvider);
    final hasItems = items.value?.isNotEmpty ?? false;
    return Scaffold(
      appBar: AppBar(
        title: const Text('失败的项目'),
        actions: [TextButton(onPressed: hasItems ? () => _retry(context, ref) : null, child: const Text('全部重试'))],
      ),
      body: items.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(child: Text(errorText(error))),
        data: (items) {
          if (items.isEmpty) {
            return const EmptyState(icon: Icons.check_circle_outline, title: '没有失败的项目', message: '所有照片都已备份或正在备份。');
          }
          final now = DateTime.now();
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              SectionGroup(
                footer: '失败的项目会按间隔自动重试，间隔逐次变长；也可以立即重试全部。',
                children: [for (final item in items) _FailedRow(item: item, now: now)],
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _retry(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final count = await ref.read(nativeProvider).backup.retryFailed();
      messenger.showSnackBar(SnackBar(content: Text('已重新排队 $count 项，开始备份')));
      ref.invalidate(failedItemsProvider);
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(errorText(error))));
    }
  }
}

class _FailedRow extends StatelessWidget {
  const _FailedRow({required this.item, required this.now});

  final FailedItem item;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return ListTile(
      leading: const Icon(Icons.error_outline, color: Colors.orange),
      title: Text(item.title ?? item.localIdentifier, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (item.error != null) Text(item.error!),
          const SizedBox(height: 2),
          Text(retryText(item, now), style: muted),
        ],
      ),
      isThreeLine: item.error != null,
    );
  }
}
