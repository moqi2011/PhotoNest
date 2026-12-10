import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'native/bridge.dart';

/// 原生接口；main() 中按平台选择真实实现或假实现
final nativeProvider = Provider<NativeBridge>((ref) => throw UnimplementedError('在 ProviderScope 中覆盖'));

/// 当前会话：null 表示未登录。会话失效、服务器地址切换由原生推送。
final sessionProvider = AsyncNotifierProvider<SessionController, SessionInfo?>(SessionController.new);

class SessionController extends AsyncNotifier<SessionInfo?> {
  NativeBridge get _native => ref.read(nativeProvider);

  @override
  Future<SessionInfo?> build() async {
    final subscription = _native.events.sessions.listen((session) => state = AsyncData(session));
    ref.onDispose(subscription.cancel);
    return _native.session.current();
  }

  /// 失败时抛出原生的 PlatformException（code 见 pigeons/native.dart）
  Future<void> login(LoginRequest request) async {
    final session = await _native.session.login(request);
    state = AsyncData(session);
  }

  Future<void> logout() async {
    await _native.session.logout();
    state = const AsyncData(null);
  }
}

/// 备份进度：先取一次当前状态，之后由原生推送
final snapshotProvider = StreamProvider<BackupSnapshot>((ref) async* {
  final native = ref.watch(nativeProvider);
  final updates = StreamController<BackupSnapshot>();
  final subscription = native.events.snapshots.listen(updates.add);
  ref.onDispose(() {
    subscription.cancel();
    updates.close();
  });
  yield await native.backup.snapshot();
  yield* updates.stream;
});

/// 相册权限
final authorizationProvider = AsyncNotifierProvider<AuthorizationController, PhotoAuthorization>(
  AuthorizationController.new,
);

class AuthorizationController extends AsyncNotifier<PhotoAuthorization> {
  NativeBridge get _native => ref.read(nativeProvider);

  @override
  Future<PhotoAuthorization> build() async {
    final subscription = _native.events.authorizations.listen((value) => state = AsyncData(value));
    ref.onDispose(subscription.cancel);
    return _native.library.authorization();
  }

  Future<void> request() async {
    state = AsyncData(await _native.library.requestAuthorization());
  }
}

/// 备份设置（含备份范围）
final settingsProvider = AsyncNotifierProvider<SettingsController, BackupSettingsData>(SettingsController.new);

class SettingsController extends AsyncNotifier<BackupSettingsData> {
  NativeBridge get _native => ref.read(nativeProvider);

  @override
  Future<BackupSettingsData> build() => _native.backup.settings();

  /// 在当前设置的副本上修改后保存
  Future<void> change(void Function(BackupSettingsData settings) edit) async {
    final current = await future;
    final next = BackupSettingsData(
      autoBackup: current.autoBackup,
      wifiOnly: current.wifiOnly,
      chargingOnly: current.chargingOnly,
      pauseOnLowPower: current.pauseOnLowPower,
      keepScreenOn: current.keepScreenOn,
      scope: BackupScopeData(allPhotos: current.scope.allPhotos, albumIds: [...current.scope.albumIds]),
    );
    edit(next);
    state = AsyncData(next);
    await _native.backup.updateSettings(next);
  }
}

/// 本机相簿（备份范围页用）；进入页面时重新读取
final albumsProvider = FutureProvider.autoDispose<List<AlbumInfo>>((ref) => ref.watch(nativeProvider).library.albums());

/// 相簿封面（JPEG），本机没有时为 null
final thumbnailProvider = FutureProvider.autoDispose.family<Uint8List?, String>(
  (ref, localIdentifier) => ref.watch(nativeProvider).library.thumbnail(localIdentifier, 120),
);

/// 失败的项目：失败数量变化时（新的失败、重试成功）重新读取
final failedItemsProvider = FutureProvider.autoDispose<List<FailedItem>>((ref) {
  ref.watch(snapshotProvider.select((s) => s.value?.counts.failed));
  return ref.watch(nativeProvider).backup.failedItems(500);
});
