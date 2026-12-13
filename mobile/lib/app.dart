import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'albums/albums_page.dart';
import 'library/library_page.dart';
import 'common/theme.dart';
import 'login/login_page.dart';
import 'native/bridge.dart';
import 'settings/settings_page.dart';
import 'state.dart';

class PhotoNestApp extends StatelessWidget {
  const PhotoNestApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const CupertinoApp(
      title: 'PhotoNest',
      debugShowCheckedModeBanner: false,
      theme: appTheme,
      locale: Locale('zh', 'CN'),
      supportedLocales: [Locale('zh', 'CN')],
      localizationsDelegates: GlobalCupertinoLocalizations.delegates,
      home: _Root(),
    );
  }
}

/// 未登录显示登录页，登录后显示三个标签页
class _Root extends ConsumerStatefulWidget {
  const _Root();

  @override
  ConsumerState<_Root> createState() => _RootState();
}

class _RootState extends ConsumerState<_Root> {
  /// 退出登录后预填上次的地址与用户名
  SessionInfo? _last;

  /// 回到前台：图库、相册重新读取（可能在 Web 端或别的设备上改过）
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        ref.read(resumeCountProvider.notifier).resumed();
        ref.invalidate(cloudAlbumsProvider);
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    return session.when(
      loading: () => const CupertinoPageScaffold(child: Center(child: CupertinoActivityIndicator())),
      error: (error, _) => CupertinoPageScaffold(child: Center(child: Text(errorText(error)))),
      data: (session) {
        if (session == null) return LoginPage(initial: _last);
        _last = session;
        return const _Home();
      },
    );
  }
}

/// 与 iOS“照片”一样：图库（全部照片的时间线）、相册，另有设置；各自有导航栈：进入下一级页面时标签栏还在（与 iOS 原生一致）
class _Home extends StatelessWidget {
  const _Home();

  @override
  Widget build(BuildContext context) {
    return CupertinoTabScaffold(
      tabBar: CupertinoTabBar(
        items: const [
          BottomNavigationBarItem(
            icon: Icon(CupertinoIcons.photo),
            activeIcon: Icon(CupertinoIcons.photo_fill),
            label: '图库',
          ),
          BottomNavigationBarItem(
            icon: Icon(CupertinoIcons.rectangle_stack),
            activeIcon: Icon(CupertinoIcons.rectangle_stack_fill),
            label: '相册',
          ),
          BottomNavigationBarItem(
            icon: Icon(CupertinoIcons.gear),
            activeIcon: Icon(CupertinoIcons.gear_solid),
            label: '设置',
          ),
        ],
      ),
      tabBuilder: (context, index) => CupertinoTabView(
        // 下一级页面的返回按钮显示这个标题（“‹ 设置”）
        defaultTitle: const ['图库', '相册', '设置'][index],
        builder: (context) => switch (index) {
          0 => const LibraryPage(),
          1 => const AlbumsPage(),
          _ => const SettingsPage(),
        },
      ),
    );
  }
}
