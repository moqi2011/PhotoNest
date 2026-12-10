import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photonest/native/bridge.dart';
import 'package:photonest/native/fake.dart';

/// 对 scripts/lan-server.sh 起的服务器验证 Linux 调试用的登录（与 iOS 的 LiveServerTests 用同一个 livetest 账号）：
///   PHOTONEST_LIVE_SERVER=http://192.168.99.88:8080 flutter test test/live_server_test.dart
void main() {
  final server = Platform.environment['PHOTONEST_LIVE_SERVER'];
  final username = Platform.environment['PHOTONEST_LIVE_USERNAME'] ?? 'livetest';
  final password = Platform.environment['PHOTONEST_LIVE_PASSWORD'] ?? 'photonest-dev';

  test('登录、刷新 Token；密码错误报 invalid_credentials', () async {
    final native = fakeNative();
    final wrong = LoginRequest(lanUrl: server!, username: username, password: 'wrong-password');
    await expectLater(
      native.session.login(wrong),
      throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'invalid_credentials')),
    );

    final session = await native.session.login(LoginRequest(lanUrl: server, username: username, password: password));
    expect(session.serverUrl, server);
    final first = await native.session.accessToken(false);
    final refreshed = await native.session.accessToken(true);
    expect(refreshed, isNot(first));
  }, skip: server == null ? '没有设置 PHOTONEST_LIVE_SERVER' : false);
}
