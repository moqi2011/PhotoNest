import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'backup/speed.dart';
import 'common/image_store.dart';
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

/// 照片缩略图（JPEG），本机没有时为 null。相册网格与相簿封面共用，同一张在滚动回来时不重复读取
final thumbnailProvider = FutureProvider.autoDispose.family<Uint8List?, String>((ref, localIdentifier) {
  // 不再显示后保留 30 秒，来回滚动时不重复读取，也不会把整个相册的缩略图都留在内存里
  final link = ref.keepAlive();
  Timer? timer;
  ref.onCancel(() => timer = Timer(const Duration(seconds: 30), link.close));
  ref.onResume(() => timer?.cancel());
  ref.onDispose(() => timer?.cancel());
  return ref.watch(nativeProvider).library.thumbnail(localIdentifier, 240);
});

/// 本机照片的大图（长边 2048，JPEG），本机没有原图时 null。大图浏览用，离开后保留 10 秒（来回翻页不重复读取）
final localImageProvider = FutureProvider.autoDispose.family<Uint8List?, String>((ref, localIdentifier) {
  final link = ref.keepAlive();
  Timer? timer;
  ref.onCancel(() => timer = Timer(const Duration(seconds: 10), link.close));
  ref.onResume(() => timer?.cancel());
  ref.onDispose(() => timer?.cancel());
  return ref.watch(nativeProvider).library.image(localIdentifier, 2048);
});

/// 相册网格每页的项目数
const gridPageSize = 120;

/// 网格内容的版本：备份进度里各状态数量或正在上传的照片变了，就重新读取已加载的页（分片进度变化不算）
final _gridRevisionProvider = Provider<String>((ref) {
  return ref.watch(
    snapshotProvider.select((s) {
      final v = s.value;
      if (v == null) return '';
      final c = v.counts;
      final uploads = v.uploads.map((u) => u.localIdentifier).join(',');
      return '${c.total} ${c.done} ${c.skipped} ${c.pending} ${c.inFlight} ${c.failed} ${c.notSelected} $uploads';
    }),
  );
});

/// 本机照片网格的第 page 页（从新到旧）；notBackedUp 时只有还没备份的
final gridPageProvider = FutureProvider.autoDispose.family<GridPage, (int, bool)>((ref, key) {
  ref.watch(_gridRevisionProvider);
  final (page, notBackedUp) = key;
  return ref.watch(nativeProvider).backup.items(page * gridPageSize, gridPageSize, notBackedUp);
});

/// 本机照片按拍摄日期分组的数量（顺序与 [gridPageProvider] 一致）
final gridDaysProvider = FutureProvider.autoDispose.family<List<DayCount>, bool>((ref, notBackedUp) {
  ref.watch(_gridRevisionProvider);
  return ref.watch(nativeProvider).backup.days(notBackedUp);
});

/// 本机照片网格中连续的一段（一天的照片，用于“全选”）
final gridRangeProvider = FutureProvider.autoDispose.family<List<GridItem>, (int, int, bool)>((ref, key) async {
  ref.watch(_gridRevisionProvider);
  final (offset, count, notBackedUp) = key;
  return (await ref.watch(nativeProvider).backup.items(offset, count, notBackedUp)).items;
});

/// 上传速度（每秒字节数），由原生推送的上传进度估算；没在上传时 null
final uploadSpeedProvider = Provider.autoDispose<double?>((ref) {
  final meter = ref.watch(_speedMeterProvider);
  final snapshot = ref.watch(snapshotProvider).value;
  if (snapshot == null) return null;
  meter.add(snapshot.uploads, DateTime.now());
  return meter.bytesPerSecond;
});

final _speedMeterProvider = Provider.autoDispose((ref) => SpeedMeter());

/// App 回到前台的次数：图库、相册据此重新读取（可能在 Web 端或别的设备上改过）
final resumeCountProvider = NotifierProvider<ResumeCount, int>(ResumeCount.new);

class ResumeCount extends Notifier<int> {
  @override
  int build() => 0;

  void resumed() => state += 1;
}

/// 图库与相册网格每行几张（手机竖屏的张数，宽屏按比例多放）：捏合在 3 / 5 / 9 之间切换，记住上次的
final gridZoomProvider = NotifierProvider<GridZoom, int>(GridZoom.new);

class GridZoom extends Notifier<int> {
  static const levels = [3, 5, 9];
  static const _key = 'gridColumns';
  var _changed = false;

  @override
  int build() {
    unawaited(_load());
    return levels.first;
  }

  Future<void> _load() async {
    final saved = await ref.read(nativeProvider).preferences.intValue(_key);
    if (!_changed && saved != null && levels.contains(saved)) state = saved;
  }

  /// 捏合：[closer] 是两指靠近（每行更多张）
  void step({required bool closer}) {
    final i = levels.indexOf(state) + (closer ? 1 : -1);
    if (i < 0 || i >= levels.length) return;
    _changed = true;
    state = levels[i];
    unawaited(ref.read(nativeProvider).preferences.setIntValue(_key, state));
  }
}

/// 云端图片的磁盘缓存；启动后清理一次超出上限的
final imageStoreProvider = Provider<ImageStore>((ref) {
  final store = ImageStore(ref.watch(nativeProvider).cloud.cacheDirectory());
  unawaited(Future(store.trim).catchError((_) {}));
  return store;
});

/// 自己的云端相册（选择备份的目标相册）
final cloudAlbumsProvider = FutureProvider.autoDispose<List<CloudAlbum>>(
  (ref) => ref.watch(nativeProvider).cloud.albums(),
);

/// 相册中照片的服务端 ID（含在 Web 端加入的），按相册；勾选、移除后在本地增减，不重新读取
final albumMembersProvider = AsyncNotifierProvider.family<AlbumMembers, Set<String>, String>(AlbumMembers.new);

class AlbumMembers extends AsyncNotifier<Set<String>> {
  AlbumMembers(this.albumId);

  final String albumId;

  @override
  Future<Set<String>> build() async => (await ref.read(nativeProvider).cloud.albumAssetIds(albumId)).toSet();

  void add(Iterable<String> assetIds) => state = AsyncData({...?state.value, ...assetIds});

  void remove(Iterable<String> assetIds) => state = AsyncData({...?state.value}..removeAll(assetIds));
}

/// 这张本机照片是否已在相册 album 中（或正要加入）
bool isInAlbum(GridItem item, String album, Set<String> members) {
  return item.pendingAlbumIds.contains(album) ||
      item.joinedAlbumIds.contains(album) ||
      (item.serverAssetId != null && members.contains(item.serverAssetId));
}

/// 服务端返回的相对地址（签名 URL）补上当前服务器地址
String? resolveServerUrl(WidgetRef ref, String? url) {
  if (url == null) return null;
  if (url.startsWith('http')) return url;
  final base = ref.read(sessionProvider).value?.serverUrl;
  if (base == null) return null;
  return base.endsWith('/') ? '${base.substring(0, base.length - 1)}$url' : '$base$url';
}

/// 相册内容（服务端），分页加载
final albumAssetsProvider = AsyncNotifierProvider.autoDispose.family<AlbumAssets, AlbumAssetsState, String>(
  AlbumAssets.new,
);

class AlbumAssetsState {
  const AlbumAssetsState(this.items, this.nextCursor, {this.loadingMore = false});

  final List<CloudAsset> items;
  final String? nextCursor;
  final bool loadingMore;
}

class AlbumAssets extends AsyncNotifier<AlbumAssetsState> {
  AlbumAssets(this.albumId);

  final String albumId;

  CloudApi get _cloud => ref.read(nativeProvider).cloud;

  @override
  Future<AlbumAssetsState> build() async {
    final page = await _cloud.albumAssets(albumId, null);
    return AlbumAssetsState(page.items, page.nextCursor);
  }

  /// 滚到底部时加载下一页
  Future<void> loadMore() async {
    final current = state.value;
    if (current == null || current.nextCursor == null || current.loadingMore) return;
    state = AsyncData(AlbumAssetsState(current.items, current.nextCursor, loadingMore: true));
    try {
      final page = await _cloud.albumAssets(albumId, current.nextCursor);
      final known = {for (final a in current.items) a.id};
      state = AsyncData(
        AlbumAssetsState([...current.items, ...page.items.where((a) => !known.contains(a.id))], page.nextCursor),
      );
    } catch (_) {
      state = AsyncData(AlbumAssetsState(current.items, current.nextCursor));
    }
  }

  /// 有照片新加入后重新读取第一页，合并到已加载的内容中（不丢掉已经加载的后几页）
  Future<void> refreshHead() async {
    final current = state.value;
    if (current == null) return;
    final page = await _cloud.albumAssets(albumId, null);
    // 只加载过第一页：直接换成新的第一页
    if (current.items.length <= page.items.length || current.nextCursor == null && page.nextCursor == null) {
      state = AsyncData(AlbumAssetsState(page.items, page.nextCursor));
      return;
    }
    final fresh = {for (final a in page.items) a.id};
    state = AsyncData(
      AlbumAssetsState([...page.items, ...current.items.where((a) => !fresh.contains(a.id))], current.nextCursor),
    );
  }

  /// 移出相册（或删除）后从列表中去掉
  void removeLocally(Set<String> ids) {
    final current = state.value;
    if (current == null) return;
    state = AsyncData(AlbumAssetsState(current.items.where((a) => !ids.contains(a.id)).toList(), current.nextCursor));
  }

  /// 收藏等改动后更新列表中的这几张
  void updateLocally(Set<String> ids, void Function(CloudAsset asset) edit) {
    final current = state.value;
    if (current == null) return;
    for (final a in current.items) {
      if (ids.contains(a.id)) edit(a);
    }
    state = AsyncData(AlbumAssetsState(current.items, current.nextCursor, loadingMore: current.loadingMore));
  }
}

/// 图库：服务端的全部照片，新拍的在前。总数与月份来自每月统计，内容按页顺序加载
final libraryProvider = AsyncNotifierProvider<LibraryTimeline, LibraryState>(LibraryTimeline.new);

class LibraryState {
  const LibraryState(this.buckets, this.items, this.nextCursor, {this.loading = false});

  /// 每月数量，新的月份在前
  final List<CloudBucket> buckets;

  /// 已加载的（新拍的在前）
  final List<CloudAsset> items;
  final String? nextCursor;
  final bool loading;

  int get total {
    final counted = buckets.fold(0, (sum, b) => sum + b.count);
    // 统计与列表之间有新照片加入时，以多的为准
    return nextCursor == null ? items.length : (counted > items.length ? counted : items.length);
  }

  /// 第 index 张（新拍的在前）所在的月份
  CloudBucket? bucketAt(int index) {
    var start = 0;
    for (final bucket in buckets) {
      start += bucket.count;
      if (index < start) return bucket;
    }
    return buckets.lastOrNull;
  }
}

class LibraryTimeline extends AsyncNotifier<LibraryState> {
  CloudApi get _cloud => ref.read(nativeProvider).cloud;

  @override
  Future<LibraryState> build() async {
    final (buckets, page) = await (_cloud.libraryBuckets(), _cloud.libraryAssets(null)).wait;
    return LibraryState(buckets, page.items, page.nextCursor);
  }

  /// 要显示第 index 张（新拍的在前）而还没加载到时，加载下一页
  Future<void> ensureLoaded(int index) async {
    final current = state.value;
    if (current == null || current.loading || current.nextCursor == null || index < current.items.length) return;
    state = AsyncData(LibraryState(current.buckets, current.items, current.nextCursor, loading: true));
    try {
      final page = await _cloud.libraryAssets(current.nextCursor);
      final known = {for (final a in current.items) a.id};
      state = AsyncData(
        LibraryState(current.buckets, [
          ...current.items,
          ...page.items.where((a) => !known.contains(a.id)),
        ], page.nextCursor),
      );
    } catch (_) {
      state = AsyncData(LibraryState(current.buckets, current.items, current.nextCursor));
    }
  }

  /// 删除后从图库中去掉（月份的数量一起减掉，不重新读取）
  void removeLocally(Set<String> ids) {
    final current = state.value;
    if (current == null) return;
    final removed = current.items.where((a) => ids.contains(a.id)).toList();
    final buckets = [
      for (final b in current.buckets)
        CloudBucket(
          year: b.year,
          month: b.month,
          count:
              b.count -
              removed.where((a) {
                final t = DateTime.fromMillisecondsSinceEpoch(a.takenAtMs);
                return t.year == b.year && t.month == b.month;
              }).length,
        ),
    ].where((b) => b.count > 0).toList();
    state = AsyncData(
      LibraryState(buckets, current.items.where((a) => !ids.contains(a.id)).toList(), current.nextCursor),
    );
  }

  /// 收藏等改动后更新图库中的这几张
  void updateLocally(Set<String> ids, void Function(CloudAsset asset) edit) {
    final current = state.value;
    if (current == null) return;
    for (final a in current.items) {
      if (ids.contains(a.id)) edit(a);
    }
    state = AsyncData(LibraryState(current.buckets, current.items, current.nextCursor, loading: current.loading));
  }

  /// 有新照片上传完成：重新读取统计与第一页（已加载的后几页保留）
  Future<void> refresh() async {
    final current = state.value;
    if (current == null) return;
    final (buckets, page) = await (_cloud.libraryBuckets(), _cloud.libraryAssets(null)).wait;
    final fresh = {for (final a in page.items) a.id};
    final keepRest = current.nextCursor != null && current.items.length > page.items.length;
    state = AsyncData(
      LibraryState(
        buckets,
        keepRest ? [...page.items, ...current.items.where((a) => !fresh.contains(a.id))] : page.items,
        keepRest ? current.nextCursor : page.nextCursor,
      ),
    );
  }
}

/// 要加入相册、还没加入的本机照片（等待上传、上传中、失败）
final albumPendingProvider = FutureProvider.autoDispose.family<List<GridItem>, String>((ref, albumId) {
  ref.watch(_gridRevisionProvider);
  return ref.watch(nativeProvider).backup.albumPending(albumId);
});

/// 正在上传的照片的进度（0~1），按 localIdentifier
final uploadProgressProvider = Provider<Map<String, double>>((ref) {
  final uploads = ref.watch(snapshotProvider.select((s) => s.value?.uploads ?? const <UploadProgress>[]));
  return {
    for (final u in uploads)
      if (u.localIdentifier != null) u.localIdentifier!: u.chunksTotal == 0 ? 0 : u.chunksDone / u.chunksTotal,
  };
});

/// 失败的项目：失败数量变化时（新的失败、重试成功）重新读取
final failedItemsProvider = FutureProvider.autoDispose<List<FailedItem>>((ref) {
  ref.watch(snapshotProvider.select((s) => s.value?.counts.failed));
  return ref.watch(nativeProvider).backup.failedItems(500);
});
