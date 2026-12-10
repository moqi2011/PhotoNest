import 'package:material_ui/material_ui.dart';

/// 云端浏览：第 3 步实现（文档 07）
class CloudPage extends StatelessWidget {
  const CloudPage({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('云端')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.photo_library_outlined, size: 56, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(height: 12),
              Text('云端相册即将上线', style: theme.textTheme.titleMedium),
              const SizedBox(height: 6),
              Text(
                '现在可以在电脑浏览器中打开服务器地址查看已备份的照片。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
