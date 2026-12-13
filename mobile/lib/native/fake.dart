import 'dart:async';
import 'dart:io' show Directory, ZLibCodec;
import 'dart:typed_data' show BytesBuilder;
import 'dart:math' as math;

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
  final cloud = FakeCloudApi();
  final backup = FakeBackupApi(events, write, cloud, tick: tick);
  cloud.onRemoved = backup.leave;
  cloud.onAlbumDeleted = backup.forgetAlbum;
  return NativeBridge(
    session: session,
    backup: backup,
    cloud: cloud,
    // 与原生一致：授权后就开始一轮（开着自动备份时上传范围内的，都会核对哪些已在服务端）
    library: FakeLibraryApi(
      onAuthorized: () async {
        events.onAuthorizationChanged(PhotoAuthorization.authorized);
        await backup.start();
      },
    ),
    diagnostics: FakeDiagnosticsApi(log),
    preferences: FakePreferencesApi(),
    events: events,
  );
}

/// 界面偏好：只在内存中
class FakePreferencesApi extends PreferencesApi {
  final values = <String, int>{};

  @override
  Future<int?> intValue(String key) async => values[key];

  @override
  Future<void> setIntValue(String key, int value) async => values[key] = value;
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

/// 模拟的相册与备份：第一次开始时“扫描”出 [libraryCount] 项，核对时较早的照片服务端已有（记为已备份），
/// 最新的 [newCount] 项服务端没有。开着自动备份时备份范围内的、以及手动加入相册的逐个“上传”（准备 1 个节拍 +
/// 每个分片 1 个节拍），其中一项第一次从 iCloud 下载失败。上传完成后加入选择的相册（[cloud]）。
class FakeBackupApi extends BackupApi {
  FakeBackupApi(this._events, this._log, this.cloud, {required this.tick, this.libraryCount = 240, this.newCount = 12});

  final NativeEventsHub _events;
  final void Function(String) _log;
  final FakeCloudApi cloud;
  final Duration tick;
  final int libraryCount;
  final int newCount;

  static const _chunks = 3;
  static const _bytes = 3200000;

  Timer? _timer;
  BackupSettingsData _settings = BackupSettingsData(
    autoBackup: true,
    wifiOnly: true,
    chargingOnly: false,
    pauseOnLowPower: true,
    keepScreenOn: false,
    scope: BackupScopeData(allPhotos: true, albumIds: []),
  );

  /// 本地数据库里的记录（扫描后才有），按编号从旧到新
  final List<_FakeItem> _items = [];
  BackupPhase _phase = BackupPhase.idle;
  _FakeItem? _current;
  int _chunk = 0;
  String? _lastError;
  int? _finishedAtMs;
  int _topPriority = 0;

  /// 从 iCloud 下载失败的那一项
  int get _failingNumber => libraryCount - 3;

  bool get _running => _timer != null;

  BackupCounts _counts() {
    int count(ItemBackupState state) => _items.where((i) => i.state == state).length;
    final done = count(ItemBackupState.done);
    return BackupCounts(
      total: _items.length,
      done: done,
      skipped: count(ItemBackupState.skipped),
      pending: count(ItemBackupState.queued),
      inFlight: count(ItemBackupState.inFlight),
      failed: count(ItemBackupState.failed),
      notSelected: count(ItemBackupState.notSelected),
      selected: _items.where(_willUpload).length,
      doneBytes: _items.where((i) => _willUpload(i) && i.state == ItemBackupState.done).length * _bytes,
    );
  }

  BackupSnapshot _build() {
    final current = _current;
    final uploading = current != null && _phase == BackupPhase.uploading;
    return BackupSnapshot(
      phase: _phase,
      isRunning: _running,
      lastError: _running ? null : _lastError,
      currentItem: _phase == BackupPhase.exporting ? current?.title : null,
      counts: _counts(),
      uploads: [
        if (uploading)
          UploadProgress(
            id: 'upload-${current.number}',
            title: current.title,
            chunksDone: _chunk - 1,
            chunksTotal: _chunks,
            bytes: _bytes,
            localIdentifier: current.id,
          ),
      ],
      finishedAtMs: _running ? null : _finishedAtMs,
    );
  }

  void _emit() => _events.onSnapshot(_build());

  /// 本机相簿的成员（与 FakeLibraryApi.albums 对应的模拟规则）
  static bool _inAlbum(int number, String albumId) => switch (albumId) {
    'album/1' => number > 200,
    'album/2' => number.isEven,
    'smart/videos' => number % 9 == 0,
    _ => number % 7 == 0,
  };

  bool _inScope(_FakeItem item) =>
      _settings.scope.allPhotos || _settings.scope.albumIds.any((album) => _inAlbum(item.number, album));

  /// 要上传：手动选的，或开着自动备份时范围内的
  bool _willUpload(_FakeItem item) => item.selected || (_settings.autoBackup && _inScope(item));

  /// 设置改变后：没传的照片按新的自动备份设置重新归为“等待上传”或“未备份”
  void _applyAutoBackup() {
    for (final item in _items) {
      if (item.state == ItemBackupState.notSelected && item.checked && _willUpload(item)) {
        item.state = ItemBackupState.queued;
      } else if (item.state == ItemBackupState.queued && !_willUpload(item)) {
        item.state = ItemBackupState.notSelected;
      }
    }
  }

  @override
  Future<BackupSnapshot> snapshot() async => _build();

  @override
  Future<void> start() async {
    if (_running) return;
    _log('开始备份（模拟）');
    _phase = BackupPhase.scanning;
    _timer = Timer.periodic(tick, (_) => _advance());
    _emit();
  }

  void _advance() {
    switch (_phase) {
      case BackupPhase.scanning:
        if (_items.isEmpty) {
          _items.addAll(List.generate(libraryCount, (i) => _FakeItem(i + 1, libraryCount)));
          _log('扫描相册：新增 $libraryCount 项');
        }
        _phase = BackupPhase.checking;
      case BackupPhase.checking:
        // 核对没选的：较早的照片服务端已有；有一张已在服务端彻底删除
        for (final item in _items) {
          if (item.state != ItemBackupState.notSelected || item.checked) continue;
          item.checked = true;
          if (item.number > libraryCount - newCount) continue;
          item.state = item.number == libraryCount - newCount - 5 ? ItemBackupState.skipped : ItemBackupState.done;
        }
        _applyAutoBackup();
        _next();
      case BackupPhase.exporting:
        final item = _current!;
        if (item.number == _failingNumber && item.failures == 0) {
          item
            ..state = ItemBackupState.failed
            ..failures += 1
            ..error = '从 iCloud 下载失败（模拟）'
            ..retryAt = DateTime.now().add(const Duration(minutes: 5));
          _lastError = '${item.title}：${item.error}';
          _next();
        } else {
          _phase = BackupPhase.uploading;
          _chunk = 1;
        }
      case BackupPhase.uploading:
        if (_chunk < _chunks) {
          _chunk += 1;
        } else {
          _current!.state = ItemBackupState.done;
          cloud.uploaded(_current!.assetId);
          _addToAlbums(_current!);
          _next();
        }
      case BackupPhase.idle || BackupPhase.paused:
        break;
    }
    _emit();
  }

  void _addToAlbums(_FakeItem item) {
    for (final album in item.albums) {
      cloud.add(album, [item.assetId]);
      if (!item.joined.contains(album)) item.joined.add(album);
    }
    item.albums.clear();
  }

  /// 下一项：后选的优先，其次新拍的
  void _next() {
    final due = _items.where((i) => i.state == ItemBackupState.queued).toList()
      ..sort((a, b) => a.priority != b.priority ? b.priority - a.priority : b.number - a.number);
    if (due.isEmpty) {
      _finish('备份结束（模拟）');
      return;
    }
    _current = due.first..state = ItemBackupState.inFlight;
    _phase = BackupPhase.exporting;
    _chunk = 0;
  }

  void _finish(String message) {
    _timer?.cancel();
    _timer = null;
    final current = _current;
    if (current != null && current.state == ItemBackupState.inFlight) current.state = ItemBackupState.queued;
    _current = null;
    _phase = BackupPhase.idle;
    _finishedAtMs = DateTime.now().millisecondsSinceEpoch;
    if (!_items.any((i) => i.state == ItemBackupState.failed)) _lastError = null;
    _log(message);
  }

  @override
  Future<void> stop() async {
    if (!_running) return;
    _finish('停止备份（模拟）');
    _emit();
  }

  @override
  Future<BackupSettingsData> settings() async => _settings;

  @override
  Future<void> updateSettings(BackupSettingsData settings) async {
    final scope = settings.scope;
    final scopeChanged =
        scope.allPhotos != _settings.scope.allPhotos || scope.albumIds.join(',') != _settings.scope.albumIds.join(',');
    final autoChanged = settings.autoBackup != _settings.autoBackup;
    if (autoChanged) _log(settings.autoBackup ? '打开自动备份' : '关闭自动备份');
    if (scopeChanged) {
      _log(scope.allPhotos ? '备份范围：全部照片' : '备份范围：${scope.albumIds.length} 个相簿 ${scope.albumIds.join(', ')}');
    }
    _settings = settings;
    // 与原生一致：开关或范围改变后按新设置重来一轮
    if ((autoChanged || scopeChanged) && _items.isNotEmpty) {
      _applyAutoBackup();
      _emit();
      if (_items.any((i) => i.state == ItemBackupState.queued)) await start();
    }
  }

  @override
  Future<List<FailedItem>> failedItems(int limit) async => [
    for (final item in _items.where((i) => i.state == ItemBackupState.failed).take(limit))
      FailedItem(
        localIdentifier: item.id,
        title: item.title,
        error: item.error,
        failures: item.failures,
        retryAtMs: item.retryAt?.millisecondsSinceEpoch,
      ),
  ];

  @override
  Future<int> retryFailed() async {
    final failed = _items.where((i) => i.state == ItemBackupState.failed).toList();
    for (final item in failed) {
      item.state = ItemBackupState.queued;
    }
    await start();
    return failed.length;
  }

  @override
  Future<void> resetLocalRecords() async {
    await stop();
    _items.clear();
    _lastError = null;
    _finishedAtMs = null;
    _emit();
  }

  @override
  Future<GridPage> items(int offset, int limit, bool notBackedUp) async {
    final sorted = _gridItems(notBackedUp);
    return GridPage(total: sorted.length, items: [for (final item in sorted.skip(offset).take(limit)) item.grid]);
  }

  /// 新的在前；notBackedUp 时不含已备份与服务端已删除的
  List<_FakeItem> _gridItems(bool notBackedUp) => [
    for (final item in _items.reversed)
      if (!notBackedUp || (item.state != ItemBackupState.done && item.state != ItemBackupState.skipped)) item,
  ];

  @override
  Future<List<DayCount>> days(bool notBackedUp) async {
    final days = <DayCount>[];
    for (final item in _gridItems(notBackedUp)) {
      final t = item.createdAt;
      final day = '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
      if (days.isNotEmpty && days.last.day == day) {
        days.last.count += 1;
      } else {
        days.add(DayCount(day: day, count: 1));
      }
    }
    return days;
  }

  @override
  Future<int> backUp(List<String> ids, String? albumId) async {
    _topPriority += 1;
    var count = 0;
    for (final item in _items.where((i) => ids.contains(i.id))) {
      if (item.state == ItemBackupState.skipped) continue;
      if (item.state == ItemBackupState.done) {
        if (albumId != null) {
          cloud.add(albumId, [item.assetId]);
          if (!item.joined.contains(albumId)) item.joined.add(albumId);
        }
        continue;
      }
      item
        ..selected = true
        ..priority = _topPriority;
      if (albumId != null && !item.albums.contains(albumId)) item.albums.add(albumId);
      if (item.state == ItemBackupState.failed || item.state == ItemBackupState.notSelected) {
        item.state = ItemBackupState.queued;
      }
      count += 1;
    }
    _log('选择备份 ${ids.length} 项（需要上传 $count 项）');
    _emit();
    if (count > 0) await start();
    return count;
  }

  @override
  Future<int> cancel(List<String> ids, String? albumId) async {
    var count = 0;
    for (final item in _items.where((i) => ids.contains(i.id))) {
      if (albumId != null) {
        if (!item.albums.remove(albumId)) continue;
        count += 1;
        if (item.albums.isNotEmpty) continue;
      }
      if (item.state == ItemBackupState.queued || item.state == ItemBackupState.failed) {
        item
          ..selected = false
          ..failures = 0
          ..albums.clear();
        // 开着自动备份时范围内的仍会上传，只是不再加入相册
        item.state = _willUpload(item) ? ItemBackupState.queued : ItemBackupState.notSelected;
        if (albumId == null) count += 1;
      }
    }
    _log('取消勾选 $count 项');
    _emit();
    return count;
  }

  @override
  Future<List<GridItem>> albumPending(String albumId) async => [
    for (final item in _items.reversed.where((i) => i.albums.contains(albumId))) item.grid,
  ];

  /// 在相册页移出相册后（FakeCloudApi 调用）
  void forgetAlbum(String albumId) {
    for (final item in _items) {
      item.albums.remove(albumId);
      item.joined.remove(albumId);
    }
    _emit();
  }

  void leave(String albumId, Iterable<String> assetIds) {
    for (final item in _items.where((i) => assetIds.contains(i.assetId))) {
      item.joined.remove(albumId);
    }
    _emit();
  }
}

class _FakeItem {
  _FakeItem(this.number, int total)
    : mediaType = number % 9 == 0 ? 'video' : (number % 6 == 0 ? 'live_photo' : 'photo'),
      // 越新的编号越大，大约每 7 小时一张
      createdAt = DateTime(2026, 12, 9, 18).subtract(Duration(hours: (total - number) * 7));

  final int number;
  final String mediaType;
  final DateTime createdAt;
  ItemBackupState state = ItemBackupState.notSelected;
  bool checked = false;
  bool selected = false;
  int priority = 0;
  int failures = 0;
  String? error;
  DateTime? retryAt;

  /// 待加入、已加入的相册
  final albums = <String>[];
  final joined = <String>[];

  String get assetId => 'asset-$number';

  String get id => 'fake/$number';
  String get title => 'IMG_${number.toString().padLeft(4, '0')}.${mediaType == 'video' ? 'MOV' : 'HEIC'}';

  GridItem get grid => GridItem(
    id: id,
    mediaType: mediaType,
    createdAtMs: createdAt.millisecondsSinceEpoch,
    isLive: mediaType == 'live_photo',
    state: state,
    error: state == ItemBackupState.failed ? error : null,
    serverAssetId: state == ItemBackupState.done ? assetId : null,
    pendingAlbumIds: [...albums],
    joinedAlbumIds: [...joined],
  );
}

/// 模拟的云端相册。“旅行”“孩子”里已有一些较早的照片（相当于在 Web 端加入的）。照片 asset-N 对应本机的 fake/N
class FakeCloudApi extends CloudApi {
  FakeCloudApi({this.libraryCount = 240});

  final int libraryCount;

  /// 移出相册时通知模拟的备份（更新本机记录）
  void Function(String albumId, Iterable<String> assetIds)? onRemoved;

  final _titles = <String, String>{'cloud/1': '旅行', 'cloud/2': '孩子', 'cloud/3': '2026 三亚'};
  final _members = <String, Set<String>>{
    'cloud/1': {for (var i = 200; i <= 210; i++) 'asset-$i'},
    'cloud/2': {for (var i = 150; i <= 179; i++) 'asset-$i'},
    'cloud/3': {},
  };
  var _next = 4;
  static const _pageSize = 60;

  /// 服务端的图库：较早的照片已在服务端（与模拟备份的核对一致：最新 12 张没有，223 已彻底删除）
  late final _library = <String>{
    for (var i = 1; i <= libraryCount - 12; i++)
      if (i != libraryCount - 12 - 5) 'asset-$i',
  };

  void add(String albumId, Iterable<String> assetIds) => _members[albumId]?.addAll(assetIds);

  /// 模拟的上传完成
  void uploaded(String assetId) => _library.add(assetId);

  DateTime _takenAt(String assetId) =>
      DateTime(2026, 12, 9, 18).subtract(Duration(hours: (libraryCount - _number(assetId)) * 7));

  /// 模拟的服务端照片：都在本机（显示本机缩略图）；没有派生文件地址，大图用本机的
  CloudAsset _asset(String id) {
    final number = _number(id);
    final video = number % 9 == 0;
    final live = number % 6 == 0 && !video;
    return CloudAsset(
      id: id,
      mediaType: video ? 'video' : (number % 6 == 0 ? 'live_photo' : 'photo'),
      takenAtMs: _takenAt(id).millisecondsSinceEpoch,
      durationMs: video ? 3000 + number * 997 % 90000 : null,
      thumbhash: _thumbhashes[number % _thumbhashes.length],
      width: number.isEven ? 4032 : 3024,
      height: number.isEven ? 3024 : 4032,
      isFavorite: favorites.contains(id),
      // 没有真的视频文件：Linux 上没有视频插件，播放时提示不能播放；测试里换成模拟的播放
      liveUrl: live ? 'http://fake/live/$number.mp4' : null,
      subtypes: [if (live) 'live'],
      localIdentifier: 'fake/$number',
    );
  }

  /// 收藏了的（模拟）
  final favorites = <String>{'asset-150', 'asset-205'};

  /// 几种模拟照片的 ThumbHash（tests/data/thumbhash_vectors.json 中的“模拟照片”“渐变”）
  static const _thumbhashes = [
    'n0mDA4BF+FeIh3kHd3YKuAeoh3iFeWg=',
    '4AcKPJqBd3eAl3mIqHdwcQb4hw==',
    'HwgKNxpwh4eAl3h3d3l5i5h3CAiHgI8H',
  ];

  CloudAssetPage _page(List<String> all, String? cursor) {
    final start = cursor == null ? 0 : int.parse(cursor);
    final end = (start + _pageSize).clamp(0, all.length);
    return CloudAssetPage(
      items: [for (final id in all.sublist(start, end)) _asset(id)],
      nextCursor: end < all.length ? '$end' : null,
    );
  }

  List<String> _newestFirst(Iterable<String> ids) => ids.toList()..sort((a, b) => _number(b) - _number(a));

  @override
  Future<List<CloudBucket>> libraryBuckets() async {
    final buckets = <CloudBucket>[];
    for (final id in _newestFirst(_library)) {
      final t = _takenAt(id);
      if (buckets.isNotEmpty && buckets.last.year == t.year && buckets.last.month == t.month) {
        buckets.last.count += 1;
      } else {
        buckets.add(CloudBucket(year: t.year, month: t.month, count: 1));
      }
    }
    return buckets;
  }

  @override
  Future<CloudAssetPage> libraryAssets(String? cursor) async => _page(_newestFirst(_library), cursor);

  static int _number(String assetId) => int.parse(assetId.substring('asset-'.length));

  /// 相册中的照片（不含回收站中的），新拍的在前
  List<String> _sorted(String albumId) => _newestFirst(_members[albumId]!.where((id) => !trash.contains(id)));

  @override
  Future<List<CloudAlbum>> albums() async => [
    for (final id in _titles.keys.toList().reversed)
      CloudAlbum(
        id: id,
        title: _titles[id]!,
        assetCount: _sorted(id).length,
        coverAssetId: _sorted(id).firstOrNull,
        coverLocalIdentifier: _sorted(id).isEmpty ? null : 'fake/${_number(_sorted(id).first)}',
      ),
  ];

  @override
  Future<CloudAlbum> createAlbum(String title) async {
    final id = 'cloud/${_next++}';
    _titles[id] = title;
    _members[id] = {};
    return CloudAlbum(id: id, title: title, assetCount: 0);
  }

  @override
  Future<CloudAlbum> renameAlbum(String albumId, String title) async {
    _album(albumId);
    _titles[albumId] = title;
    return (await albums()).firstWhere((a) => a.id == albumId);
  }

  @override
  Future<void> deleteAlbum(String albumId) async {
    _titles.remove(albumId);
    _members.remove(albumId);
    onAlbumDeleted?.call(albumId);
  }

  /// 删除相册后：备份记录中不再待加入这个相册
  void Function(String albumId)? onAlbumDeleted;

  Set<String> _album(String albumId) =>
      _members[albumId] ?? (throw PlatformException(code: 'not_found', message: '相册已不存在'));

  @override
  Future<List<String>> albumAssetIds(String albumId) async {
    _album(albumId);
    return _sorted(albumId);
  }

  @override
  Future<CloudAssetPage> albumAssets(String albumId, String? cursor) async {
    _album(albumId);
    return _page(_sorted(albumId), cursor);
  }

  @override
  Future<int> addAssets(String albumId, List<String> assetIds) async {
    _requireAll(assetIds);
    _album(albumId).addAll(assetIds);
    return assetIds.length;
  }

  @override
  Future<int> removeAssets(String albumId, List<String> assetIds) async {
    _album(albumId).removeAll(assetIds);
    onRemoved?.call(albumId, assetIds);
    return assetIds.length;
  }

  /// 删除了的（在回收站中）
  final trash = <String>{};

  @override
  Future<AssetDetailData> assetDetail(String assetId) async {
    if (!_library.contains(assetId)) throw PlatformException(code: 'not_found', message: '照片已不存在');
    final asset = _asset(assetId);
    final number = _number(assetId);
    return AssetDetailData(
      id: assetId,
      filename: 'IMG_${number.toString().padLeft(4, '0')}.${asset.mediaType == 'video' ? 'MOV' : 'HEIC'}',
      fileSize: 2400000 + number * 1000,
      takenAtMs: asset.takenAtMs,
      tzOffsetMinutes: 480,
      cameraMake: 'Apple',
      cameraModel: 'iPhone 16 Pro',
      lensModel: 'iPhone 16 Pro back triple camera 6.765mm f/1.78',
      fNumber: 1.78,
      exposureTime: 1 / 120,
      iso: 50,
      focalLength: 6.765,
      focalLength35: 24,
      width: asset.width,
      height: asset.height,
      latitude: number.isEven ? 18.2528 : null,
      longitude: number.isEven ? 109.5119 : null,
      albums: [
        for (final id in _titles.keys)
          if (_members[id]!.contains(assetId)) AlbumRefData(id: id, title: _titles[id]!),
      ],
      note: '',
      isFavorite: favorites.contains(assetId),
    );
  }

  void _requireAll(List<String> ids) {
    if (!ids.every(_library.contains)) throw PlatformException(code: 'not_found', message: '照片已不存在');
  }

  @override
  Future<int> setFavorite(List<String> assetIds, bool favorite) async {
    _requireAll(assetIds);
    favorite ? favorites.addAll(assetIds) : favorites.removeAll(assetIds);
    return assetIds.length;
  }

  /// 删除：从图库与所有相册中移除（服务端的相册成员关系保留，恢复后回来）
  @override
  Future<int> deleteAssets(List<String> assetIds) async {
    _requireAll(assetIds);
    _library.removeAll(assetIds);
    trash.addAll(assetIds);
    return assetIds.length;
  }

  @override
  Future<int> restoreAssets(List<String> assetIds) async {
    final restoring = assetIds.where(trash.contains).toList();
    trash.removeAll(restoring);
    _library.addAll(restoring);
    return restoring.length;
  }

  @override
  Future<String> cacheDirectory() async => _cacheDirectory.path;

  late final _cacheDirectory = Directory.systemTemp.createTempSync('photonest-images');
}

class FakeLibraryApi extends LibraryApi {
  FakeLibraryApi({this.onAuthorized});

  final Future<void> Function()? onAuthorized;
  PhotoAuthorization _authorization = PhotoAuthorization.notDetermined;
  final _thumbnails = <String, Uint8List>{};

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
    AlbumInfo(id: 'album/1', title: '旅行', count: 128, coverId: 'fake/230', isSmart: false),
    AlbumInfo(id: 'album/2', title: '孩子', count: 2346, coverId: 'fake/201', isSmart: false),
    AlbumInfo(id: 'album/3', title: '2025 年春节回老家拍的全家福和年夜饭', count: 57, coverId: 'fake/77', isSmart: false),
    AlbumInfo(id: 'album/4', title: '空相簿', count: 0, isSmart: false),
    AlbumInfo(id: 'smart/favorites', title: '个人收藏', count: 42, coverId: 'fake/150', isSmart: true),
    AlbumInfo(id: 'smart/videos', title: '视频', count: 96, coverId: 'fake/225', isSmart: true),
    AlbumInfo(id: 'smart/screenshots', title: '截屏', count: 310, isSmart: true),
  ];

  /// 按 ID 生成的“风景”缩略图（PNG），每张颜色不同
  @override
  Future<Uint8List?> thumbnail(String localIdentifier, int side) async =>
      _thumbnails.putIfAbsent(localIdentifier, () => fakeLandscape(localIdentifier.hashCode));

  /// 大图与缩略图相同（模拟的风景图本来就小）
  @override
  Future<Uint8List?> image(String localIdentifier, int maxSide) => thumbnail(localIdentifier, maxSide);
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

  /// 调试时没有分享面板：记下调用次数
  var shared = 0;

  @override
  Future<void> shareLog() async => shared += 1;
}

// ---------------------------------------------------------------------------
// 假缩略图：64×64 的 PNG，天空渐变 + 起伏的山
// ---------------------------------------------------------------------------

Uint8List fakeLandscape(int seed) {
  const size = 64;
  final random = math.Random(seed);
  final hue = random.nextDouble() * 360;
  final sky = _hsv(hue, 0.35, 0.95);
  final horizon = _hsv((hue + 30) % 360, 0.25, 1);
  final hill = _hsv((hue + 120) % 360, 0.55, 0.55);
  final phase = random.nextDouble() * 6;
  final pixels = BytesBuilder();
  for (var y = 0; y < size; y++) {
    pixels.addByte(0); // 每行的过滤方式：无
    for (var x = 0; x < size; x++) {
      final ground = size * 0.62 + 6 * math.sin(x / 9 + phase);
      final List<int> color;
      if (y > ground) {
        final shade = 1 - (y - ground) / size;
        color = [for (final c in hill) (c * shade).round()];
      } else {
        final t = y / ground;
        color = [for (var i = 0; i < 3; i++) (sky[i] + (horizon[i] - sky[i]) * t).round()];
      }
      pixels.add(color);
    }
  }
  final header = ByteData(13)
    ..setUint32(0, size)
    ..setUint32(4, size)
    ..setUint8(8, 8) // 位深
    ..setUint8(9, 2); // RGB
  return Uint8List.fromList([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
    ..._chunk('IHDR', header.buffer.asUint8List()),
    ..._chunk('IDAT', ZLibCodec().encode(pixels.takeBytes())),
    ..._chunk('IEND', const []),
  ]);
}

List<int> _hsv(double h, double s, double v) {
  final c = v * s;
  final x = c * (1 - ((h / 60) % 2 - 1).abs());
  final m = v - c;
  final (r, g, b) = switch (h ~/ 60) {
    0 => (c, x, 0.0),
    1 => (x, c, 0.0),
    2 => (0.0, c, x),
    3 => (0.0, x, c),
    4 => (x, 0.0, c),
    _ => (c, 0.0, x),
  };
  return [((r + m) * 255).round(), ((g + m) * 255).round(), ((b + m) * 255).round()];
}

List<int> _chunk(String type, List<int> data) {
  final body = [...type.codeUnits, ...data];
  final length = ByteData(4)..setUint32(0, data.length);
  final crc = ByteData(4)..setUint32(0, _crc32(body));
  return [...length.buffer.asUint8List(), ...body, ...crc.buffer.asUint8List()];
}

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (var k = 0; k < 8; k++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  return crc ^ 0xFFFFFFFF;
}
