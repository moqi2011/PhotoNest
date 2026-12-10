import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';

import 'bridge.dart';

/// 不在 iOS 上运行时（Linux 桌面调界面、测试）的原生接口假实现。
///
/// 登录真的发到服务器（例如 scripts/lan-server.sh 起的开发服务器），之后浏览云端用的是真实数据；
/// 备份没有真的相册，只模拟进度，用来调备份页的各种状态。
NativeBridge fakeNative({Dio? dio, Duration tick = const Duration(milliseconds: 500)}) {
  final events = NativeEventsHub();
  final log = <String>[];
  void write(String message) => log.add('${DateTime.now().toIso8601String()} $message');
  final session = FakeSessionApi(dio ?? Dio(), events, write);
  final backup = FakeBackupApi(events, write, tick: tick);
  return NativeBridge(
    session: session,
    backup: backup,
    // 与原生一致：授权后开着自动备份就开始
    library: FakeLibraryApi(
      onAuthorized: () async {
        if ((await backup.settings()).autoBackup) await backup.start();
      },
    ),
    diagnostics: FakeDiagnosticsApi(log),
    events: events,
  );
}

PlatformException _error(String code, String message) => PlatformException(code: code, message: message);

class FakeSessionApi extends SessionApi {
  FakeSessionApi(this._dio, this._events, this._log);

  final Dio _dio;
  final NativeEventsHub _events;
  final void Function(String) _log;
  SessionInfo? _session;
  String? _access;
  String? _refresh;

  @override
  Future<SessionInfo?> current() async => _session;

  @override
  Future<SessionInfo> login(LoginRequest request) async {
    final candidates = [
      request.lanUrl,
      request.wanUrl,
    ].whereType<String>().map((s) => s.trim()).where((s) => s.isNotEmpty);
    for (final address in candidates) {
      final uri = Uri.tryParse(address);
      if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https') || uri.host.isEmpty) {
        throw _error('bad_address', '地址格式不对：$address（例如 http://192.168.1.10:8080）');
      }
    }
    for (final address in candidates) {
      final Response<Map<String, dynamic>> response;
      try {
        response = await _dio.post<Map<String, dynamic>>(
          '$address/api/v1/auth/token',
          data: {
            'username': request.username,
            'password': request.password,
            'device': {'name': 'Linux 调试'},
          },
        );
      } on DioException catch (error) {
        switch (error.response?.statusCode) {
          case 401:
            throw _error('invalid_credentials', '用户名或密码错误');
          case 429:
            throw _error('login_locked', '登录失败次数过多，请稍后再试');
          case null:
            continue; // 连不上，试下一个地址
          default:
            throw _error('internal', '登录失败：${error.response?.statusCode}');
        }
      }
      _access = response.data?['access'] as String?;
      _refresh = response.data?['refresh'] as String?;
      _log('已登录 ${request.username}（$address）');
      return _session = SessionInfo(
        username: request.username,
        serverUrl: address,
        lanUrl: request.lanUrl,
        wanUrl: request.wanUrl,
      );
    }
    throw _error('unreachable', '连接不上服务器。请检查地址，以及手机与服务器是否在同一网络');
  }

  @override
  Future<void> logout() async {
    _session = null;
    _access = null;
    _refresh = null;
    _log('已退出登录');
  }

  @override
  Future<String> accessToken(bool forceRefresh) async {
    final session = _session;
    if (session == null || _access == null) throw _error('not_logged_in', '还没有登录');
    if (forceRefresh) {
      try {
        final response = await _dio.post<Map<String, dynamic>>(
          '${session.serverUrl}/api/v1/auth/token/refresh',
          data: {'refresh': _refresh},
        );
        _access = response.data?['access'] as String?;
        _refresh = response.data?['refresh'] as String?;
      } on DioException {
        await logout();
        _events.onSessionChanged(null);
        throw _error('not_logged_in', '登录已过期');
      }
    }
    return _access!;
  }
}

/// 模拟一轮备份：扫描 → 核对 → 逐个上传，每个文件 4 个分片
class FakeBackupApi extends BackupApi {
  FakeBackupApi(this._events, this._log, {required this.tick});

  final NativeEventsHub _events;
  final void Function(String) _log;
  final Duration tick;
  Timer? _timer;
  BackupSettingsData _settings = BackupSettingsData(
    autoBackup: true,
    wifiOnly: true,
    chargingOnly: false,
    pauseOnLowPower: true,
    keepScreenOn: false,
    scope: BackupScopeData(allPhotos: true, albumIds: []),
  );
  BackupSnapshot _snapshot = BackupSnapshot(
    phase: BackupPhase.idle,
    isRunning: false,
    counts: BackupCounts(total: 0, done: 0, skipped: 0, pending: 0, inFlight: 0, failed: 0, doneBytes: 0),
    uploads: [],
  );
  int _step = 0;

  static const _total = 12;
  static const _failing = 7;

  void _emit(BackupSnapshot snapshot) {
    _snapshot = snapshot;
    _events.onSnapshot(snapshot);
  }

  BackupCounts _counts(int done, int failed) => BackupCounts(
    total: _total,
    done: done,
    skipped: 0,
    pending: _total - done - failed,
    inFlight: 0,
    failed: failed,
    doneBytes: done * 3200000,
  );

  @override
  Future<BackupSnapshot> snapshot() async => _snapshot;

  @override
  Future<void> start() async {
    if (_timer != null) return;
    _log('开始备份（模拟）');
    _step = 0;
    _timer = Timer.periodic(tick, (_) => _advance());
  }

  void _advance() {
    _step += 1;
    if (_step == 1) {
      _emit(BackupSnapshot(phase: BackupPhase.scanning, isRunning: true, counts: _counts(0, 0), uploads: []));
      return;
    }
    if (_step == 2) {
      _emit(BackupSnapshot(phase: BackupPhase.checking, isRunning: true, counts: _counts(0, 0), uploads: []));
      return;
    }
    // 第 3 步起：每个文件用 5 个节拍（准备 + 4 个分片）
    final index = (_step - 3) ~/ 5;
    final chunk = (_step - 3) % 5;
    final failed = index > _failing ? 1 : 0;
    final done = index - failed;
    if (index >= _total) {
      _timer?.cancel();
      _timer = null;
      _log('备份结束（模拟）');
      _emit(
        BackupSnapshot(
          phase: BackupPhase.idle,
          isRunning: false,
          counts: _counts(_total - 1, 1),
          uploads: [],
          lastError: 'IMG_0008.HEIC：从 iCloud 下载失败（模拟）',
          finishedAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      return;
    }
    final title = 'IMG_${(index + 1).toString().padLeft(4, '0')}.HEIC';
    _emit(
      BackupSnapshot(
        phase: chunk == 0 ? BackupPhase.exporting : BackupPhase.uploading,
        isRunning: true,
        currentItem: chunk == 0 ? title : null,
        counts: _counts(done, failed),
        uploads: chunk == 0
            ? []
            : [UploadProgress(id: '$index', title: title, chunksDone: chunk - 1, chunksTotal: 4, bytes: 3200000)],
      ),
    );
  }

  @override
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    _log('停止备份（模拟）');
    _emit(
      BackupSnapshot(
        phase: BackupPhase.idle,
        isRunning: false,
        counts: _snapshot.counts,
        uploads: [],
        finishedAtMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  @override
  Future<BackupSettingsData> settings() async => _settings;

  @override
  Future<void> updateSettings(BackupSettingsData settings) async {
    final scope = settings.scope;
    if (scope.allPhotos != _settings.scope.allPhotos ||
        scope.albumIds.join(',') != _settings.scope.albumIds.join(',')) {
      _log(scope.allPhotos ? '备份范围：全部照片' : '备份范围：${scope.albumIds.length} 个相簿 ${scope.albumIds.join(', ')}');
    }
    _settings = settings;
  }

  @override
  Future<List<FailedItem>> failedItems(int limit) async => [
    if (_snapshot.counts.failed > 0)
      FailedItem(
        localIdentifier: 'fake/8',
        title: 'IMG_0008.HEIC',
        error: '从 iCloud 下载失败（模拟）',
        failures: 2,
        retryAtMs: DateTime.now().add(const Duration(minutes: 5)).millisecondsSinceEpoch,
      ),
  ];

  @override
  Future<int> retryFailed() async {
    final failed = _snapshot.counts.failed;
    await start();
    return failed;
  }

  @override
  Future<void> resetLocalRecords() async {
    await stop();
    _emit(BackupSnapshot(phase: BackupPhase.idle, isRunning: false, counts: _counts(0, 0), uploads: []));
  }
}

class FakeLibraryApi extends LibraryApi {
  FakeLibraryApi({this.onAuthorized});

  final Future<void> Function()? onAuthorized;
  PhotoAuthorization _authorization = PhotoAuthorization.notDetermined;

  @override
  Future<PhotoAuthorization> authorization() async => _authorization;

  @override
  Future<PhotoAuthorization> requestAuthorization() async {
    _authorization = PhotoAuthorization.authorized;
    await onAuthorized?.call();
    return _authorization;
  }

  @override
  Future<void> presentLimitedPicker() async {}

  @override
  Future<void> openSettings() async {}

  @override
  Future<List<AlbumInfo>> albums() async => [
    AlbumInfo(id: 'album/1', title: '旅行', count: 128, isSmart: false),
    AlbumInfo(id: 'album/2', title: '孩子', count: 2346, isSmart: false),
    AlbumInfo(id: 'album/3', title: '2025 年春节回老家拍的全家福和年夜饭', count: 57, isSmart: false),
    AlbumInfo(id: 'album/4', title: '空相簿', count: 0, isSmart: false),
    AlbumInfo(id: 'smart/favorites', title: '个人收藏', count: 42, isSmart: true),
    AlbumInfo(id: 'smart/videos', title: '视频', count: 96, isSmart: true),
    AlbumInfo(id: 'smart/screenshots', title: '截屏', count: 310, isSmart: true),
  ];

  @override
  Future<Uint8List?> thumbnail(String localIdentifier, int side) async => null;
}

class FakeDiagnosticsApi extends DiagnosticsApi {
  FakeDiagnosticsApi(this._log);

  final List<String> _log;

  @override
  Future<String> logText() async => _log.join('\n');

  @override
  Future<String> logFilePath() async => '';

  @override
  Future<void> clearLog() async => _log.clear();

  @override
  Future<String> appVersion() async => '0.1.0 (Linux 调试)';
}
