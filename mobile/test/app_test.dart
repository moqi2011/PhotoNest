import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photonest/app.dart';
import 'package:photonest/native/bridge.dart';
import 'package:photonest/native/fake.dart';
import 'package:photonest/settings/settings_page.dart';
import 'package:photonest/state.dart';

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

Future<(NativeBridge, StubSession)> pumpApp(WidgetTester tester, {SessionInfo? session}) async {
  final fake = fakeNative(tick: const Duration(milliseconds: 10));
  final stub = StubSession()..session = session;
  final native = NativeBridge(
    session: stub,
    backup: fake.backup,
    cloud: fake.cloud,
    library: fake.library,
    diagnostics: fake.diagnostics,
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

void main() {
  testWidgets('登录：密码错误时显示原生给的提示，正确后进入备份页', (tester) async {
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
    expect(find.text('尚未开始备份'), findsOneWidget);
  });

  testWidgets('备份页：先请求相册权限，授权后扫描并核对，网格显示哪些已在服务器上', (tester) async {
    await pumpApp(
      tester,
      session: SessionInfo(username: 'ios', serverUrl: 'http://s', lanUrl: 'http://s'),
    );

    expect(find.text('需要访问相册才能备份照片。'), findsOneWidget);
    // 开着“打开 App 时继续备份”：授权后原生直接扫描、核对
    await tester.tap(find.text('允许访问'));
    await tester.pump();
    expect(find.text('需要访问相册才能备份照片。'), findsNothing);

    // 模拟：扫描、核对各 1 个节拍；没选照片，不上传
    await tester.pump(const Duration(milliseconds: 35));
    await tester.pumpAndSettle();
    expect(find.textContaining('选择照片开始备份'), findsOneWidget);
    expect(find.textContaining('已备份 228 / 240'), findsOneWidget);
    // 最新的一张服务器上没有：没有角标；较早的显示实心云
    expect(
      find.descendant(of: find.byKey(const ValueKey('fake/240')), matching: find.byIcon(CupertinoIcons.cloud_fill)),
      findsNothing,
    );
    expect(
      find.descendant(of: find.byKey(const ValueKey('fake/228')), matching: find.byIcon(CupertinoIcons.cloud_fill)),
      findsOneWidget,
    );
  });

  testWidgets('相册网格：先选相册，点照片勾选即备份并加入相册；再点取消或移出相册', (tester) async {
    final (native, _) = await pumpApp(
      tester,
      session: SessionInfo(username: 'ios', serverUrl: 'http://s', lanUrl: 'http://s'),
    );
    await tester.tap(find.text('允许访问'));
    await tester.pump(const Duration(milliseconds: 35));
    await tester.pumpAndSettle();
    Finder check(String id) =>
        find.descendant(of: find.byKey(ValueKey(id)), matching: find.byIcon(CupertinoIcons.checkmark));
    Future<int> count(String title) async =>
        (await native.cloud.albums()).firstWhere((a) => a.title == title).assetCount;

    // 还没选相册：点照片先选相册，选好后这张就勾上并开始上传
    expect(find.textContaining('选择要备份到的相册'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('fake/240')));
    await tester.pumpAndSettle();
    await tapText(tester, '旅行');
    await tester.pumpAndSettle(); // 模拟的上传完成
    expect(check('fake/240'), findsOneWidget);
    expect(await count('旅行'), 12);
    expect((await native.backup.settings()).currentAlbumId, 'cloud/1');

    // 在 Web 端加入过的（较早的照片）也是勾上的；再点一下移出相册
    expect(check('fake/205'), findsOneWidget);
    await centerOn(tester, 'fake/205');
    await tester.tap(find.byKey(const ValueKey('fake/205')));
    await tester.pumpAndSettle();
    expect(check('fake/205'), findsNothing);
    expect(await count('旅行'), 11);
    // 回到顶部
    await tester.fling(find.byKey(const ValueKey('fake/205')), const Offset(0, 2000), 3000);
    await tester.pumpAndSettle();

    // 换到新建的相册：勾选已在服务端的直接加入，不重复上传
    await tester.tap(find.textContaining('旅行'));
    await tester.pumpAndSettle();
    await tapText(tester, '新建相册…');
    await tester.enterText(find.byKey(const ValueKey('album-title')), '测试相册');
    await tester.pumpAndSettle();
    await tapText(tester, '创建');
    expect(check('fake/240'), findsNothing); // 这个相册里还没有
    await tester.tap(find.byKey(const ValueKey('fake/228')));
    await tester.pumpAndSettle();
    expect(check('fake/228'), findsOneWidget);
    expect(await count('测试相册'), 1);

    // 还没传完的再点一下：取消上传
    await tester.tap(find.byKey(const ValueKey('fake/239')));
    await tester.pump();
    await native.backup.stop();
    await tester.pumpAndSettle();
    expect(check('fake/239'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('fake/239')));
    await tester.pumpAndSettle();
    expect(check('fake/239'), findsNothing);
    final page = await native.backup.items(0, 3);
    expect(page.items[1].state, ItemBackupState.notSelected);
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

  testWidgets('备份范围：选相簿后才能保存，保存交给原生', (tester) async {
    final (native, _) = await pumpApp(
      tester,
      session: SessionInfo(username: 'ios', serverUrl: 'http://s', lanUrl: 'http://s'),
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
    await tester.tap(find.text('允许访问')); // 授权后自动扫描、核对
    await tester.pump(const Duration(milliseconds: 35));
    await tester.pumpAndSettle();
    // 选中最新的 12 张：每张 4 个节拍，其中一张下载失败
    await native.backup.backUp([for (var i = 229; i <= 240; i++) 'fake/$i'], null);
    await tester.pump(const Duration(milliseconds: 10 * 60));
    await tester.pumpAndSettle();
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
    await tapText(tester, '清空日志');
    expect(find.text('没有日志'), findsOneWidget);
    expect(await native.diagnostics.logText(), isEmpty);
  });
}
