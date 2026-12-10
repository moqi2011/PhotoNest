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

  testWidgets('备份页：先请求相册权限，开始后显示原生推送的进度', (tester) async {
    await pumpApp(
      tester,
      session: SessionInfo(username: 'ios', serverUrl: 'http://s', lanUrl: 'http://s'),
    );

    expect(find.text('需要访问相册才能备份照片。'), findsOneWidget);
    // 开着自动备份：授权后原生直接开始
    await tester.tap(find.text('允许访问'));
    await tester.pump();
    expect(find.text('需要访问相册才能备份照片。'), findsNothing);

    // 模拟进度：扫描、核对之后先准备最新的一张；网格显示扫描出的照片
    await tester.pump(const Duration(milliseconds: 25));
    await tester.pump();
    expect(find.textContaining('正在准备 IMG_0240.HEIC'), findsOneWidget);
    expect(find.textContaining('剩余 12'), findsOneWidget);
    expect(find.byKey(const ValueKey('fake/240')), findsOneWidget);

    await tester.tap(find.text('停止'));
    await tester.pumpAndSettle();
    expect(find.text('开始'), findsOneWidget);
  });

  testWidgets('相册网格：多选后不备份、恢复备份、立即备份', (tester) async {
    final (native, _) = await pumpApp(
      tester,
      session: SessionInfo(username: 'ios', serverUrl: 'http://s', lanUrl: 'http://s'),
    );
    await tester.tap(find.text('允许访问'));
    await tester.pump(const Duration(milliseconds: 25));
    await native.backup.stop();
    await tester.pumpAndSettle();

    await tester.tap(find.text('选择'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('fake/239')));
    await tester.tap(find.byKey(const ValueKey('fake/238')));
    await tester.pumpAndSettle();
    expect(find.text('已选择 2 项'), findsOneWidget);

    await tapText(tester, '不备份');
    await tapText(tester, '不备份'); // 确认
    var counts = (await native.backup.snapshot()).counts;
    expect(counts.excluded, 2);
    expect(find.text('已选择 2 项'), findsNothing); // 退出选择模式
    expect(find.byIcon(CupertinoIcons.eye_slash_fill), findsNWidgets(2));

    // 都是不备份的：工具栏变成“恢复备份”
    await tester.tap(find.text('选择'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('fake/239')));
    await tester.pumpAndSettle();
    await tapText(tester, '恢复备份');
    counts = (await native.backup.snapshot()).counts;
    expect(counts.excluded, 1);
    await native.backup.stop(); // 恢复后开着自动备份会开始，先停下

    // 立即备份：不备份的也恢复，开始备份
    await tester.tap(find.text('选择'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('fake/238')));
    await tester.pumpAndSettle();
    await tapText(tester, '立即备份');
    expect(find.text('1 项已排到最前面'), findsOneWidget);
    expect((await native.backup.snapshot()).counts.excluded, 0);
    await native.backup.stop();
    await tester.pump(const Duration(seconds: 2));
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
    await pumpApp(
      tester,
      session: SessionInfo(username: 'ios', serverUrl: 'http://s', lanUrl: 'http://s'),
    );
    await tester.tap(find.text('允许访问')); // 授权后自动开始
    // 模拟的一轮：2 个节拍扫描与核对，最新的 12 个文件各 4 个节拍
    await tester.pump(const Duration(milliseconds: 10 * 70));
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
