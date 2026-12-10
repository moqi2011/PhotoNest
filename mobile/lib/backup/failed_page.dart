import 'package:cupertino_ui/cupertino_ui.dart';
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
    return CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(
        middle: const Text('失败的项目'),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: hasItems ? () => _retry(context, ref) : null,
          child: const Text('全部重试'),
        ),
      ),
      child: items.when(
        loading: () => const Center(child: CupertinoActivityIndicator()),
        error: (error, _) => Center(child: Text(errorText(error))),
        data: (items) {
          if (items.isEmpty) {
            return const EmptyState(icon: CupertinoIcons.checkmark_circle, title: '没有失败的项目', message: '所有照片都已备份或正在备份。');
          }
          final now = DateTime.now();
          return ListView(
            children: [
              Section(
                footer: '失败的项目会按间隔自动重试，间隔逐次变长；也可以立即重试全部。',
                children: [for (final item in items) _FailedTile(item: item, now: now)],
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _retry(BuildContext context, WidgetRef ref) async {
    try {
      final count = await ref.read(nativeProvider).backup.retryFailed();
      if (context.mounted) showToast(context, '已重新排队 $count 项');
      ref.invalidate(failedItemsProvider);
    } catch (error) {
      if (context.mounted) showToast(context, errorText(error), icon: CupertinoIcons.xmark);
    }
  }
}

class _FailedTile extends StatelessWidget {
  const _FailedTile({required this.item, required this.now});

  final FailedItem item;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            CupertinoIcons.exclamationmark_circle_fill,
            color: context.resolve(CupertinoColors.systemOrange),
            size: 22,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title ?? item.localIdentifier,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 17, color: context.label),
                ),
                if (item.error != null) ...[
                  const SizedBox(height: 2),
                  Text(item.error!, style: TextStyle(fontSize: 15, color: context.secondaryLabel)),
                ],
                const SizedBox(height: 2),
                Text(retryText(item, now), style: TextStyle(fontSize: 13, color: context.secondaryLabel)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
