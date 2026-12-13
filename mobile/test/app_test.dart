import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photonest/app.dart';
import 'package:photonest/common/timeline_grid.dart';
import 'package:photonest/native/bridge.dart';
import 'package:photonest/native/fake.dart';
import 'package:photonest/albums/add_photos_sheet.dart';
import 'package:photonest/albums/album_page.dart';
import 'package:photonest/albums/tiles.dart';
import 'package:photonest/settings/settings_page.dart';
import 'package:photonest/state.dart';
import 'package:photonest/viewer/viewer_page.dart';

import 'fake_video_player.dart';

/// 登录不发网络请求：密码为 right 时成功
class StubSession extends SessionApi {
  SessionInfo? session;
  LoginRequest? lastRequest;

  @override
  Future<SessionInfo?> current() async => session;

  @override
  Future<SessionInfo> login(LoginRequest request) async {
    lastRequest = request;
    if (request.password != 'right') {
      throw PlatformException(code: 'invalid_credentials', message: '用户名或密码错误');
    }
    return session = SessionInfo(username: request.username, serverUrl: request.lanUrl, lanUrl: request.lanUrl);
  }

  @override
  Future<void> logout() async => session = null;

  @override
  Future<String> accessToken(bool forceRefresh) async => 'token';
}

/// [autoBackup] 默认关闭：多数测试只看手动加入相册的上传
Future<(NativeBridge, StubSession)> pumpApp(
  WidgetTester tester, {
  SessionInfo? session,
  bool autoBackup = false,
}) async {
  final fake = fakeNative(tick: const Duration(milliseconds: 10));
  final settings = await fake.backup.settings();
  await fake.backup.updateSettings(settings..autoBackup = autoBackup);
  final stub = StubSession()..session = session;
  final native = NativeBridge(
    session: stub,
    backup: fake.backup,
    cloud: fake.cloud,
    library: fake.library,
    diagnostics: fake.diagnostics,
    preferences: fake.preferences,
    events: fake.events,
  );
  await tester.pumpWidget(
    ProviderScope(overrides: [nativeProvider.overrideWithValue(native)], child: const PhotoNestApp()),
  );
  await tester.pumpAndSettle();
  return (native, stub);
}

/// 测试窗口较小，先滚动到可见再点
Future<void> tapText(WidgetTester tester, String text) async {
  final finder = find.text(text).last;
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// 把网格中的一格滚到屏幕中间（避开导航栏与标签栏）
Future<void> centerOn(WidgetTester tester, String id) async {
  await Scrollable.ensureVisible(tester.element(find.byKey(ValueKey(id))), alignment: 0.5);
  await tester.pumpAndSettle();
}

/// 在“添加照片”中往下滚，直到这一格出现
Future<void> scrollSheetTo(WidgetTester tester, String id) async {
  final sheet = find.descendant(of: find.byType(AddPhotosSheet), matching: find.byType(Scrollable)).first;
  await tester.scrollUntilVisible(find.byKey(ValueKey(id)), 200, scrollable: sheet);
  await tester.pumpAndSettle();
}

/// 切到“相册”标签
Future<void> openAlbums(WidgetTester tester) async {
  await tester.tap(find.text('相册'));
  await tester.pumpAndSettle();
}

final session = SessionInfo(username: 'ios', serverUrl: 'http://s', lanUrl: 'http://s');

void main() {
  testWidgets('登录：密码错误时显示原生给的提示，正确后进入图库', (tester) async {
    final (_, stub) = await pumpApp(tester);

    expect(find.text('登录'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('lan')), ' http://192.168.1.10:8080 ');
    await tester.enterText(find.byKey(const ValueKey('username')), 'ios');
    await tester.enterText(find.byKey(const ValueKey('password')), 'wrong');
    await tapText(tester, '登录');
    expect(find.text('用户名或密码错误'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('password')), 'right');
    await tapText(tester, '登录');

    expect(stub.lastRequest!.lanUrl, 'http://192.168.1.10:8080');
    expect(stub.lastRequest!.wanUrl, isNull);
    await tester.pumpAndSettle();
    // 首页是图库
    expect(find.text('227 项'), findsOneWidget);
    await openAlbums(tester);
    expect(find.text('旅行'), findsOneWidget);
    expect(find.text('2026 三亚'), findsOneWidget);
  });

  testWidgets('相册：从底部上拉选择照片添加，已在服务端的直接加入，其余在后台上传后加入', (tester) async {
    final (native, _) = await pumpApp(tester, session: session);
    Future<int> count(String title) async =>
        (await native.cloud.albums()).firstWhere((a) => a.title == title).assetCount;
    await tester.pumpAndSettle();
    await openAlbums(tester);
    await tapText(tester, '旅行');
    // 与图库相同的时间线：上方显示月份与相册名
    expect(find.byKey(const ValueKey('timeline-month')), findsOneWidget);
    expect(find.text('旅行 · 11 项'), findsOneWidget);
    // 相册中已有的（在 Web 端加入的）
    expect(find.byKey(const ValueKey('asset-210')), findsOneWidget);
    expect(find.byKey(const ValueKey('asset-200')), findsOneWidget);

    // 添加：先请求相册权限，授权后读取本机相册
    await tester.tap(find.byKey(const ValueKey('add-photos')));
    await tester.pumpAndSettle();
    expect(find.text('添加到“旅行”'), findsOneWidget);
    expect(find.text('需要访问相册才能备份照片。'), findsOneWidget);
    await tester.tap(find.text('允许访问'));
    await tester.pump(const Duration(milliseconds: 35));
    await tester.pumpAndSettle();
    expect(find.text('需要访问相册才能备份照片。'), findsNothing);

    // 最新的一张服务器上没有（要上传），228 已在服务端（直接加入）
    await tester.tap(find.byKey(const ValueKey('fake/240')));
    await scrollSheetTo(tester, 'fake/228');
    await tester.tap(find.byKey(const ValueKey('fake/228')));
    await tester.pump();

    // 已在相册中的是灰色的勾，不能再选
    await scrollSheetTo(tester, 'fake/210');
    expect(
      find.descendant(of: find.byKey(const ValueKey('fake/210')), matching: find.byKey(const ValueKey('in-album'))),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('fake/210')));
    await tester.pump();
    await tester.pumpAndSettle(const Duration(seconds: 2));
    expect(find.text('已选择 2 项'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('add-confirm')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('已添加 2 项，在后台上传'), findsOneWidget);
    expect(find.byKey(const ValueKey('asset-228')), findsOneWidget);

    // 模拟的上传完成后加入相册
    await tester.pumpAndSettle();
    expect(await count('旅行'), 13);
    expect(find.textContaining('正在加入'), findsNothing);
    expect(find.byKey(const ValueKey('asset-240')), findsOneWidget);
    await tester.pump(const Duration(seconds: 3)); // 提示自动消失
  });

  testWidgets('添加照片：按天全选 / 取消，横向拖动连选，只看未备份的', (tester) async {
    final (native, _) = await pumpApp(tester, session: session);
    await tester.pumpAndSettle();
    await native.library.requestAuthorization();
    await tester.pump(const Duration(milliseconds: 35));
    await tester.pumpAndSettle();
    await openAlbums(tester);
    await tapText(tester, '旅行');
    await tester.tap(find.byKey(const ValueKey('add-photos')));
    await tester.pumpAndSettle();
    final days = await native.backup.days(false);

    // 第一天全选，再点取消
    await tester.tap(find.byKey(const ValueKey('day-toggle')).first);
    await tester.pumpAndSettle();
    expect(find.text('已选择 ${days.first.count} 项'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('day-toggle')).first, matching: find.text('取消')), findsOne);
    await tester.tap(find.byKey(const ValueKey('day-toggle')).first);
    await tester.pumpAndSettle();
    expect(find.text('添加到“旅行”'), findsOneWidget);

    // 横向拖动：从最新的一张拖到第三张
    final gesture = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('fake/240'))));
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(find.byKey(const ValueKey('fake/238'))));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('已选择 3 项'), findsOneWidget);

    // 只看未备份的：已在服务端的（228）不显示，已选的保留
    await tester.tap(find.text('未备份'));
    await tester.pumpAndSettle();
    final notBackedUp = await native.backup.items(0, 1000, true);
    expect(notBackedUp.items.any((i) => i.id == 'fake/228'), isFalse);
    expect(notBackedUp.total, lessThan((await native.backup.items(0, 1, false)).total));
    expect(find.byKey(const ValueKey('fake/240')), findsOneWidget);
    expect(find.text('已选择 3 项'), findsOneWidget);
    await scrollSheetTo(tester, notBackedUp.items.last.id);
    expect(find.byKey(const ValueKey('fake/228')), findsNothing);
  });

  testWidgets('相册：移出相册（照片仍在服务端）；还没传完的可以不加入；新建相册后进入', (tester) async {
    final (native, _) = await pumpApp(tester, session: session);
    await tester.pumpAndSettle();
    await openAlbums(tester);
    await tapText(tester, '孩子');
    // 点开大图，从工具栏移出相册：移走后显示前一张，关闭后网格里也没有了
    await tester.tap(find.byKey(const ValueKey('asset-179')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('slide-asset-179')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('viewer-remove-from-album')));
    await tester.pumpAndSettle();
    await tapText(tester, '从相册移除');
    await tester.pump();
    expect(find.byKey(const ValueKey('slide-asset-178')), findsOneWidget);
    expect((await native.cloud.albumAssetIds('cloud/2')).length, 29);
    await tester.tap(find.byKey(const ValueKey('viewer-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('asset-179')), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 2));

    // 还没传完的：不加入（取消上传）
    await native.library.requestAuthorization();
    await tester.pump(const Duration(milliseconds: 35));
    await tester.pumpAndSettle();
    await native.backup.backUp(['fake/239'], 'cloud/2');
    await native.backup.stop();
    await tester.pumpAndSettle();
    expect(find.textContaining('正在加入 1 项'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('fake/239')));
    await tester.pumpAndSettle();
    await tapText(tester, '不加入相册');
    expect(find.textContaining('正在加入'), findsNothing);
    expect((await native.backup.items(0, 3, false)).items[1].state, ItemBackupState.notSelected);

    // 新建相册：建好直接进入，是空的
    Navigator.of(tester.element(find.byType(AlbumPage))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('new-album')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('album-title')), '测试相册');
    await tester.pumpAndSettle();
    await tapText(tester, '创建');
    expect(find.text('相册是空的'), findsOneWidget);
    expect(find.text('测试相册'), findsWidgets);
  });

  testWidgets('图库：全部照片按时间排列，新拍的在最下面，上方显示月份；上传完成后出现', (tester) async {
    final (native, _) = await pumpApp(tester, session: session);
    await tester.pumpAndSettle();
    expect(find.text('227 项'), findsOneWidget);
    // 打开时停在最下面：最新的（227、228 在最后一行）在屏幕上，最早的不在
    expect(find.byKey(const ValueKey('asset-228')), findsOneWidget);
    expect(find.byKey(const ValueKey('asset-1')), findsNothing);
    expect(find.text('2026年12月'), findsNothing); // 最上面一行是更早的月份
    expect(find.byKey(const ValueKey('timeline-month')), findsOneWidget);

    // 往上滚到最早：按页加载，月份变成最早的
    for (var i = 0; i < 10 && find.byKey(const ValueKey('asset-1')).evaluate().isEmpty; i++) {
      await tester.fling(find.byType(CustomScrollView), const Offset(0, 1500), 4000);
      await tester.pumpAndSettle();
    }
    expect(find.byKey(const ValueKey('asset-1')), findsOneWidget);
    final first = await native.cloud.libraryBuckets();
    expect(find.text('${first.last.year}年${first.last.month}月'), findsOneWidget);

    // 上传一张后出现在图库
    await native.library.requestAuthorization();
    await tester.pump(const Duration(milliseconds: 35));
    await tester.pumpAndSettle();
    await native.backup.backUp(['fake/240'], null);
    await tester.pumpAndSettle();
    expect(find.text('228 项'), findsOneWidget);
  });

  testWidgets('大图：点一张进入，往左滑看更新的、往右滑看更早的；下拉关闭', (tester) async {
    await pumpApp(tester, session: session);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('asset-227')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('slide-asset-227')), findsOneWidget);
    expect(find.byKey(const ValueKey('viewer-local')), findsOneWidget); // 本机有这张：用本机大图
    final date = DateTime(2026, 12, 9, 18).subtract(const Duration(hours: 13 * 7));
    expect(find.text('${date.year}年${date.month}月${date.day}日'), findsOneWidget);

    await tester.fling(find.byKey(const ValueKey('viewer-pages')), const Offset(-400, 0), 1500);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('slide-asset-228')), findsOneWidget);
    await tester.fling(find.byKey(const ValueKey('viewer-pages')), const Offset(400, 0), 1500);
    await tester.pumpAndSettle();
    await tester.fling(find.byKey(const ValueKey('viewer-pages')), const Offset(400, 0), 1500);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('slide-asset-226')), findsOneWidget);

    // 双击放大：放大时不能翻页；再双击还原
    ScrollPhysics? physics() => tester.widget<PageView>(find.byKey(const ValueKey('viewer-pages'))).physics;
    final center = tester.getCenter(find.byKey(const ValueKey('viewer-pages')));
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(center);
    await tester.pumpAndSettle();
    expect(physics(), isA<NeverScrollableScrollPhysics>());
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(center);
    await tester.pumpAndSettle();
    expect(physics(), isA<PageScrollPhysics>());

    // 点一下隐藏上下两栏，再点显示
    await tester.tapAt(tester.getCenter(find.byKey(const ValueKey('viewer-pages'))));
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      tester
          .widget<IgnorePointer>(
            find.ancestor(of: find.byKey(const ValueKey('viewer-close')), matching: find.byType(IgnorePointer)).first,
          )
          .ignoring,
      isTrue,
    );
    await tester.tapAt(tester.getCenter(find.byKey(const ValueKey('viewer-pages'))));
    await tester.pump(const Duration(milliseconds: 400));

    await tester.drag(find.byKey(const ValueKey('viewer-pages')), const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('viewer-pages')), findsNothing);
    expect(find.byKey(const ValueKey('asset-227')), findsOneWidget);
  });

  testWidgets('大图：翻到还没加载的页时先占位，再加载', (tester) async {
    await pumpApp(tester, session: session);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('asset-228')));
    await tester.pumpAndSettle();
    // 第一页只有最新的 60 张；直接翻到第 70 张（新拍的在前：228…224、222… → asset-157）
    final pages = tester.widget<PageView>(find.byKey(const ValueKey('viewer-pages'))).controller!;
    pages.jumpToPage(227 - 1 - 70);
    await tester.pump();
    expect(find.byType(CupertinoActivityIndicator), findsWidgets);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('slide-asset-157')), findsOneWidget);
  });

  testWidgets('网格多选：点选、横向拖动连续选择，收藏、添加到相册、删除', (tester) async {
    final (native, _) = await pumpApp(tester, session: session);
    await tester.pumpAndSettle();
    String subtitle() => tester.widget<Text>(find.byKey(const ValueKey('timeline-subtitle'))).data!;

    await tester.tap(find.byKey(const ValueKey('select')));
    await tester.pumpAndSettle();
    expect(subtitle(), '选择项目');
    expect(find.byKey(const ValueKey('selection-toolbar')), findsOneWidget);
    // 选择中点照片是勾选，不打开大图
    await tester.tap(find.byKey(const ValueKey('asset-228')));
    await tester.tap(find.byKey(const ValueKey('asset-227')));
    await tester.pumpAndSettle();
    expect(find.byType(ViewerPage), findsNothing);
    expect(subtitle(), '已选择 2 项');
    await tester.tap(find.byKey(const ValueKey('asset-227')));
    await tester.pumpAndSettle();
    expect(subtitle(), '已选择 1 项');

    // 收藏后退出选择
    await tester.tap(find.byKey(const ValueKey('selection-favorite')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('selection-toolbar')), findsNothing);
    expect(subtitle(), '227 项');
    expect((await native.cloud.assetDetail('asset-228')).isFavorite, isTrue);

    // 横向拖动：从 228 拖到 225，中间的都选上
    await tester.tap(find.byKey(const ValueKey('select')));
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('asset-228'))));
    await gesture.moveBy(const Offset(-30, 0));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(find.byKey(const ValueKey('asset-225'))));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(subtitle(), '已选择 4 项');
    for (final id in ['225', '226', '227', '228']) {
      expect(find.byKey(ValueKey('selected-asset-$id')), findsOneWidget);
    }

    // 添加到相册
    await tester.tap(find.byKey(const ValueKey('selection-add-to-album')));
    await tester.pumpAndSettle();
    expect(find.text('添加 4 项到'), findsOneWidget);
    await tapText(tester, '2026 三亚');
    expect(find.text('已添加到“2026 三亚”'), findsOneWidget);
    expect((await native.cloud.albumAssetIds('cloud/3')).toSet(), {'asset-225', 'asset-226', 'asset-227', 'asset-228'});
    await tester.pumpAndSettle(const Duration(seconds: 2));

    // 删除两项
    await tester.tap(find.byKey(const ValueKey('select')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('asset-228')));
    await tester.tap(find.byKey(const ValueKey('asset-226')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('selection-delete')));
    await tester.pumpAndSettle();
    await tapText(tester, '删除 2 项');
    expect(subtitle(), '225 项');
    expect(find.byKey(const ValueKey('asset-228')), findsNothing);
    expect((await native.cloud.albumAssetIds('cloud/3')).length, 2);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('相册中多选：从相册移除', (tester) async {
    final (native, _) = await pumpApp(tester, session: session);
    await tester.pumpAndSettle();
    await openAlbums(tester);
    await tapText(tester, '旅行');
    await tester.tap(find.byKey(const ValueKey('select')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('asset-210')));
    await tester.tap(find.byKey(const ValueKey('asset-209')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('selection-remove-from-album')));
    await tester.pumpAndSettle();
    await tapText(tester, '从相册移除');
    expect(find.byKey(const ValueKey('asset-210')), findsNothing);
    expect((await native.cloud.albumAssetIds('cloud/1')).length, 9);
    // 照片仍在图库中
    expect((await native.cloud.assetDetail('asset-210')).albums, isEmpty);
    await tester.pumpAndSettle(const Duration(seconds: 2));
  });

  testWidgets('网格捏合：每行 3 → 5 → 9 张，再放大回来；记住上次的', (tester) async {
    final (native, _) = await pumpApp(tester, session: session);
    await tester.pumpAndSettle();
    double side() => tester.getSize(find.byType(CloudThumbnail).first).width;
    Future<void> pinch(double from, double to) async {
      final center = tester.getCenter(find.byType(TimelineGrid));
      final a = await tester.startGesture(center - Offset(from, 0));
      final b = await tester.startGesture(center + Offset(from, 0));
      for (var i = 1; i <= 5; i++) {
        final d = from + (to - from) * i / 5;
        await a.moveTo(center - Offset(d, 0));
        await b.moveTo(center + Offset(d, 0));
        await tester.pump();
      }
      await a.up();
      await b.up();
      await tester.pumpAndSettle();
    }

    // 测试窗口 800 宽：每行 3 张的密度是 6 列
    final three = side();
    expect(three, closeTo((800 - 5 * 2) / 6, 0.5));
    await pinch(150, 60); // 两指靠近：每行更多张
    expect(side(), lessThan(three));
    expect((native.preferences as FakePreferencesApi).values['gridColumns'], 5);
    await pinch(150, 60);
    expect((native.preferences as FakePreferencesApi).values['gridColumns'], 9);
    await pinch(150, 60); // 已经最小，不再变
    expect((native.preferences as FakePreferencesApi).values['gridColumns'], 9);
    // 最新的一张仍在屏幕上
    expect(find.byKey(const ValueKey('asset-228')), findsOneWidget);
    await pinch(60, 150);
    await pinch(60, 150);
    expect(side(), closeTo(three, 0.5));
  });

  testWidgets('相册菜单：重命名、删除（照片仍在图库）；回到前台时重新读取', (tester) async {
    final (native, _) = await pumpApp(tester, session: session);
    await tester.pumpAndSettle();
    await openAlbums(tester);
    await tapText(tester, '旅行');

    await tester.tap(find.byKey(const ValueKey('album-menu')));
    await tester.pumpAndSettle();
    await tapText(tester, '重命名');
    expect(find.text('重命名相册'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('album-title')), '去海边');
    await tester.pumpAndSettle();
    await tapText(tester, '存储');
    expect(find.text('去海边 · 11 项'), findsOneWidget);

    // 在别处（Web 端）往相册里加了照片：回到前台后出现
    await native.cloud.addAssets('cloud/1', ['asset-220']);
    expect(find.byKey(const ValueKey('asset-220')), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('asset-220')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('album-menu')));
    await tester.pumpAndSettle();
    await tapText(tester, '删除相册');
    expect(find.text('删除相册“去海边”？'), findsOneWidget);
    await tapText(tester, '删除相册');
    // 回到相册列表
    expect(find.byType(AlbumPage), findsNothing);
    expect(find.text('去海边'), findsNothing);
    expect(find.text('孩子'), findsOneWidget);
    expect((await native.cloud.assetDetail('asset-205')).albums, isEmpty);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('大图工具栏：收藏、详情、删除后可以撤销', (tester) async {
    final (native, _) = await pumpApp(tester, session: session);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('asset-228')));
    await tester.pumpAndSettle();

    // 收藏：图标变实心，网格上出现角标（关闭大图后看）
    await tester.tap(find.byKey(const ValueKey('viewer-favorite')));
    await tester.pumpAndSettle();
    expect(find.byIcon(CupertinoIcons.heart_fill), findsWidgets);
    expect((await native.cloud.assetDetail('asset-228')).isFavorite, isTrue);

    // 详情
    await tester.tap(find.byKey(const ValueKey('viewer-info')));
    await tester.pumpAndSettle();
    expect(find.text('IMG_0228.HEIC'), findsOneWidget);
    expect(find.text('Apple iPhone 16 Pro'), findsOneWidget);
    expect(find.text('ƒ/1.78 · 1/120 s · ISO 50 · 24 mm'), findsOneWidget);
    expect(find.text('18.2528° N, 109.5119° E'), findsOneWidget);
    await tapText(tester, '完成');

    // 删除：确认后从图库移除，显示下一张；撤销后回来
    await tester.tap(find.byKey(const ValueKey('viewer-delete')));
    await tester.pumpAndSettle();
    await tapText(tester, '删除照片');
    expect(find.byKey(const ValueKey('slide-asset-227')), findsOneWidget);
    expect(find.text('226 项'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('undo')));
    await tester.pumpAndSettle();
    expect(find.text('227 项'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('视频：点播放才加载原视频（带 Token），可暂停；翻到别的页时停止', (tester) async {
    final video = FakeVideoPlayer.install();
    await pumpApp(tester, session: session);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('asset-225'))); // 225 是视频
    await tester.pumpAndSettle();
    expect(video.opened, isEmpty);
    await tester.tap(find.byKey(const ValueKey('video-play')));
    await tester.pumpAndSettle();
    expect(video.opened.single.uri, 'http://s/api/v1/assets/asset-225/files/original?inline=true');
    expect(video.opened.single.httpHeaders, {'Authorization': 'Bearer token'});
    expect(video.isPlaying(0), isTrue);
    expect(find.byKey(const ValueKey('video-progress')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('video-toggle')));
    await tester.pump();
    expect(video.isPlaying(0), isFalse);
    await tester.tap(find.byKey(const ValueKey('video-toggle')));
    await tester.pump();
    expect(video.isPlaying(0), isTrue);

    await tester.fling(find.byKey(const ValueKey('viewer-pages')), const Offset(-400, 0), 1500);
    await tester.pumpAndSettle();
    expect(video.isPlaying(0), isFalse);
  });

  testWidgets('实况照片：显示“实况”，按住播放配对的视频，松开停止', (tester) async {
    final video = FakeVideoPlayer.install();
    await pumpApp(tester, session: session);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('asset-222'))); // 222 是实况照片
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('viewer-live-badge')), findsOneWidget);

    final gesture = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('slide-asset-222'))));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(video.opened.single.uri, 'http://fake/live/222.mp4');
    expect(video.isPlaying(0), isTrue);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(video.isPlaying(0), isFalse);
  });

  testWidgets('设置：修改开关交给原生保存；退出登录回到登录页', (tester) async {
    final (native, _) = await pumpApp(
      tester,
      session: SessionInfo(username: 'ios', serverUrl: 'http://s', lanUrl: 'http://s'),
    );
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    expect((await native.backup.settings()).wifiOnly, isTrue);
    await tester.tap(find.text('仅在 Wi-Fi 下备份'));
    await tester.pumpAndSettle();
    expect((await native.backup.settings()).wifiOnly, isFalse);

    // 列表按需构建，先滚到底部让按钮出现
    await tester.scrollUntilVisible(
      find.text('退出登录'),
      200,
      scrollable: find.descendant(of: find.byType(SettingsPage), matching: find.byType(Scrollable)),
    );
    await tapText(tester, '退出登录');
    await tapText(tester, '退出登录'); // 底部的确认操作表
    expect(find.text('登录'), findsOneWidget);
  });

  testWidgets('自动备份：范围内的照片不用选也上传；关闭后不再显示备份范围，只上传手动添加的', (tester) async {
    final (native, _) = await pumpApp(
      tester,
      session: SessionInfo(username: 'ios', serverUrl: 'http://s', lanUrl: 'http://s'),
      autoBackup: true,
    );
    await native.library.requestAuthorization(); // 授权后扫描、核对，范围内服务端没有的自动上传
    await tester.pump(const Duration(milliseconds: 35));
    await tester.pumpAndSettle();
    var counts = (await native.backup.snapshot()).counts;
    expect(counts.notSelected, 0);
    expect(counts.selected, counts.total);
    await tester.pump(const Duration(milliseconds: 10 * 60));
    await tester.pumpAndSettle();
    counts = (await native.backup.snapshot()).counts;
    expect(counts.pending + counts.inFlight, 0);
    expect(counts.failed, 1); // 模拟的 iCloud 下载失败

    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('备份范围'), findsOneWidget);
    await tester.tap(find.text('自动备份'));
    await tester.pumpAndSettle();
    expect((await native.backup.settings()).autoBackup, isFalse);
    expect(find.text('备份范围'), findsNothing);
    expect(find.textContaining('只上传在相册中手动添加的照片'), findsOneWidget);
  });

  testWidgets('自动备份按相簿：范围外的不自动上传', (tester) async {
    final (native, _) = await pumpApp(
      tester,
      session: SessionInfo(username: 'ios', serverUrl: 'http://s', lanUrl: 'http://s'),
      autoBackup: true,
    );
    await native.backup.updateSettings(
      (await native.backup.settings())..scope = BackupScopeData(allPhotos: false, albumIds: ['album/2']),
    );
    await native.library.requestAuthorization();
    await tester.pump(const Duration(milliseconds: 35));
    await tester.pumpAndSettle();
    await native.backup.stop();
    final items = (await native.backup.items(0, 12, false)).items; // 最新的 12 张服务端没有：偶数号在“孩子”里
    for (final item in items) {
      final number = int.parse(item.id.split('/').last);
      expect(item.state == ItemBackupState.notSelected, number.isOdd, reason: item.id);
    }
  });

  testWidgets('备份范围：选相簿后才能保存，保存交给原生', (tester) async {
    final (native, _) = await pumpApp(
      tester,
      session: SessionInfo(username: 'ios', serverUrl: 'http://s', lanUrl: 'http://s'),
      autoBackup: true,
    );
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('全部照片'), findsOneWidget);
    await tapText(tester, '备份范围');

    CupertinoButton save() => tester.widget<CupertinoButton>(find.widgetWithText(CupertinoButton, '保存'));
    expect(save().onPressed, isNull); // 没有改动
    await tapText(tester, '选择的相簿');
    expect(find.text('请至少选择一个相簿'), findsOneWidget);
    expect(save().onPressed, isNull);

    await tapText(tester, '旅行');
    await tapText(tester, '截屏');
    expect(save().onPressed, isNotNull);
    await tapText(tester, '保存');

    final scope = (await native.backup.settings()).scope;
    expect(scope.allPhotos, isFalse);
    expect(scope.albumIds, unorderedEquals(['album/1', 'smart/screenshots']));
    expect(find.text('2 个相簿'), findsOneWidget); // 回到设置页
  });

  testWidgets('失败列表：备份结束后从提醒进入，显示原因并可全部重试', (tester) async {
    final (native, _) = await pumpApp(
      tester,
      session: SessionInfo(username: 'ios', serverUrl: 'http://s', lanUrl: 'http://s'),
    );
    await native.library.requestAuthorization(); // 授权后自动扫描、核对
    await tester.pump(const Duration(milliseconds: 35));
    await tester.pumpAndSettle();
    // 选中最新的 12 张：每张 4 个节拍，其中一张下载失败
    await native.backup.backUp([for (var i = 229; i <= 240; i++) 'fake/$i'], null);
    await tester.pump(const Duration(milliseconds: 10 * 60));
    await tester.pumpAndSettle();
    await openAlbums(tester); // 上传状态与提醒在相册列表上方
    expect(find.text('开始'), findsOneWidget);

    expect(find.textContaining('备份完成，1 项失败'), findsOneWidget);

    await tapText(tester, '查看失败的项目');
    expect(find.text('IMG_0237.HEIC'), findsOneWidget);
    expect(find.text('从 iCloud 下载失败（模拟）'), findsOneWidget);
    expect(find.textContaining('自动重试（已失败 1 次）'), findsOneWidget);

    await tapText(tester, '全部重试');
    expect(find.text('已重新排队 1 项'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 10 * 70));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2)); // 提示自动消失
    expect(find.text('已重新排队 1 项'), findsNothing);
  });

  testWidgets('诊断日志：显示原生的日志，可以清空', (tester) async {
    final (native, _) = await pumpApp(
      tester,
      session: SessionInfo(username: 'ios', serverUrl: 'http://s', lanUrl: 'http://s'),
    );
    await native.backup.start(); // 写两行日志
    await native.backup.stop();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('诊断日志'),
      200,
      scrollable: find.descendant(of: find.byType(SettingsPage), matching: find.byType(Scrollable)),
    );
    await tapText(tester, '诊断日志');
    expect(find.textContaining('停止备份（模拟）'), findsOneWidget);

    await tester.tap(find.byIcon(CupertinoIcons.ellipsis_circle));
    await tester.pumpAndSettle();
    await tapText(tester, '分享日志文件…');
    expect((native.diagnostics as FakeDiagnosticsApi).shared, 1);

    await tester.tap(find.byIcon(CupertinoIcons.ellipsis_circle));
    await tester.pumpAndSettle();
    await tapText(tester, '清空日志');
    expect(find.text('没有日志'), findsOneWidget);
    expect(await native.diagnostics.logText(), isEmpty);
  });
}
