import 'package:cupertino_ui/cupertino_ui.dart';

import '../common/group.dart';

/// 云端浏览：第 3 步实现（文档 07）
class CloudPage extends StatelessWidget {
  const CloudPage({super.key});

  @override
  Widget build(BuildContext context) {
    return const CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(middle: Text('云端')),
      child: EmptyState(
        icon: CupertinoIcons.photo_on_rectangle,
        title: '云端相册即将上线',
        message: '现在可以在电脑浏览器中打开服务器地址查看已备份的照片。',
      ),
    );
  }
}
