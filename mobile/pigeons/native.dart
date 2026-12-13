// 原生接口定义（文档 07 第 4 节）。修改后运行 scripts/gen-app-native.sh 重新生成
// lib/native/native.g.dart 与 ios/Runner/Native/Native.g.swift，不要手改生成的文件。
//
// 类型名与 PhotoNestKit 中的区分开（SessionInfo、BackupSettingsData……）：Swift 里它们在同一个模块。
// 错误：原生抛出带 code 的错误，code 见各方法的说明。
import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/native/native.g.dart',
    dartOptions: DartOptions(),
    swiftOut: 'ios/Runner/Native/Native.g.swift',
    swiftOptions: SwiftOptions(errorClassName: 'NativeError'),
    dartPackageName: 'photonest',
  ),
)
// ---------------------------------------------------------------------------
// 会话
// ---------------------------------------------------------------------------
class SessionInfo {
  SessionInfo({required this.username, required this.serverUrl, required this.lanUrl, this.wanUrl});

  String username;

  /// 当前使用的地址（内网或外网，回到前台时原生重新探测）
  String serverUrl;
  String lanUrl;
  String? wanUrl;
}

class LoginRequest {
  LoginRequest({required this.lanUrl, this.wanUrl, required this.username, required this.password});

  String lanUrl;
  String? wanUrl;
  String username;
  String password;
}

@HostApi()
abstract class SessionApi {
  SessionInfo? current();

  /// 失败时错误码：bad_address（地址格式不对）、unreachable（都连不上）、
  /// invalid_credentials（用户名或密码错误）、login_locked（失败次数过多）、internal
  @async
  SessionInfo login(LoginRequest request);

  /// 停止备份、取消上传、清除凭据与本地备份记录
  @async
  void logout();

  /// 剩余有效期不足 60 秒或 forceRefresh 时先刷新；失败时错误码 not_logged_in
  @async
  String accessToken(bool forceRefresh);
}

// ---------------------------------------------------------------------------
// 备份
// ---------------------------------------------------------------------------

enum BackupPhase { idle, scanning, checking, exporting, uploading, paused }

class BackupCounts {
  BackupCounts({
    required this.total,
    required this.done,
    required this.skipped,
    required this.pending,
    required this.inFlight,
    required this.failed,
    required this.notSelected,
    required this.selected,
    required this.doneBytes,
  });

  /// 相册中的全部
  int total;

  /// 服务端已有（本机上传的，或核对发现已有的）
  int done;
  int skipped;

  /// 选了要备份、等待上传
  int pending;
  int inFlight;
  int failed;

  /// 没选、服务端也没有
  int notSelected;

  /// 选了要备份的（含已完成的），算进度用
  int selected;
  int doneBytes;
}

class UploadProgress {
  UploadProgress({
    required this.id,
    required this.title,
    required this.chunksDone,
    required this.chunksTotal,
    this.bytes,
    this.localIdentifier,
  });

  /// 上传会话 ID
  String id;
  String title;
  int chunksDone;
  int chunksTotal;
  int? bytes;

  /// 对应的照片（相册网格里显示上传进度）
  String? localIdentifier;
}

class ScanCounts {
  ScanCounts({required this.added, required this.modified, required this.removed});

  int added;
  int modified;
  int removed;
}

class BackupSnapshot {
  BackupSnapshot({
    required this.phase,
    required this.isRunning,
    this.pauseReason,
    this.lastError,
    this.currentItem,
    required this.counts,
    required this.uploads,
    this.lastScan,
    this.finishedAtMs,
  });

  BackupPhase phase;
  bool isRunning;
  String? pauseReason;
  String? lastError;

  /// 正在导出（准备）的文件名
  String? currentItem;
  BackupCounts counts;
  List<UploadProgress> uploads;
  ScanCounts? lastScan;

  /// 上一轮结束时间（毫秒时间戳）
  int? finishedAtMs;
}

class BackupScopeData {
  BackupScopeData({required this.allPhotos, required this.albumIds});

  bool allPhotos;
  List<String> albumIds;
}

class BackupSettingsData {
  BackupSettingsData({
    required this.autoBackup,
    required this.wifiOnly,
    required this.chargingOnly,
    required this.pauseOnLowPower,
    required this.keepScreenOn,
    required this.scope,
  });

  bool autoBackup;
  bool wifiOnly;
  bool chargingOnly;
  bool pauseOnLowPower;
  bool keepScreenOn;
  BackupScopeData scope;
}

class FailedItem {
  FailedItem({required this.localIdentifier, this.title, this.error, required this.failures, this.retryAtMs});

  String localIdentifier;
  String? title;
  String? error;
  int failures;
  int? retryAtMs;
}

/// 相册网格里每一项的备份状态
enum ItemBackupState {
  /// 没选、服务端也没有
  notSelected,

  /// 选了要备份，等待上传
  queued,

  /// 正在核对、导出或上传
  inFlight,
  done,
  failed,

  /// 服务端已彻底删除，不再上传
  skipped,
}

/// 相册网格的一项（本地数据库中的记录，即备份范围内的照片与视频）
class GridItem {
  GridItem({
    required this.id,
    required this.mediaType,
    this.createdAtMs,
    required this.isLive,
    required this.state,
    this.error,
    this.serverAssetId,
    required this.pendingAlbumIds,
    required this.joinedAlbumIds,
  });

  /// PHAsset.localIdentifier
  String id;

  /// photo / video / live_photo
  String mediaType;
  int? createdAtMs;
  bool isLive;
  ItemBackupState state;

  /// 失败原因
  String? error;

  /// 服务端已有时的 Asset ID（与相册内容比对）
  String? serverAssetId;

  /// 备份完成后要加入的相册
  List<String> pendingAlbumIds;

  /// 本机加入过的相册（在 Web 端加入的要查服务端）
  List<String> joinedAlbumIds;
}

/// 一天拍的照片数量；day 是“2026-12-09”，没有拍摄时间的为 null（在最后）
class DayCount {
  DayCount({this.day, required this.count});

  String? day;
  int count;
}

class GridPage {
  GridPage({required this.total, required this.items});

  int total;
  List<GridItem> items;
}

@HostApi()
abstract class BackupApi {
  @async
  BackupSnapshot snapshot();

  void start();

  void stop();

  BackupSettingsData settings();

  /// 备份范围改变时，原生决定是否立即按新范围重新扫描
  void updateSettings(BackupSettingsData settings);

  @async
  List<FailedItem> failedItems(int limit);

  /// 返回重新排队的数量，并开始备份
  @async
  int retryFailed();

  @async
  void resetLocalRecords();

  /// 相册网格：按拍摄时间从新到旧，offset 开始的 limit 项；notBackedUp 时只要还没备份的
  @async
  GridPage items(int offset, int limit, bool notBackedUp);

  /// 相册网格按拍摄日期（手机的时区）分组的数量，顺序与 items 一致
  @async
  List<DayCount> days(bool notBackedUp);

  /// 备份选中的照片到云端相册 albumId（null 表示只进照片库）：排到最前面，失败的立即重试，然后开始备份；
  /// 已备份的直接加入相册。返回要上传的数量（已备份的不算）
  @async
  int backUp(List<String> ids, String? albumId);

  /// 取消勾选（还没加入相册的）：albumId 为 null 时取消备份（还没开始上传的不再上传，正在上传的让它传完）；
  /// 否则不再加入这个相册，没有别的待加入相册时取消备份。返回改动的数量
  @async
  int cancel(List<String> ids, String? albumId);

  /// 要加入这个相册、还没加入的（等待上传、上传中、失败），相册页显示在最前面
  @async
  List<GridItem> albumPending(String albumId);
}

/// 云端相册（自己的）
class CloudAlbum {
  CloudAlbum({
    required this.id,
    required this.title,
    required this.assetCount,
    this.coverUrl,
    this.coverAssetId,
    this.coverLocalIdentifier,
  });

  String id;
  String title;
  int assetCount;

  /// 封面缩略图的签名 URL（相对服务器地址），相册为空时为 null
  String? coverUrl;

  /// 封面照片的服务端 ID（图片缓存的键）
  String? coverAssetId;

  /// 封面照片在本机时的 localIdentifier（优先用本机缩略图）
  String? coverLocalIdentifier;
}

/// 相册或图库中的一张（服务端）
class CloudAsset {
  CloudAsset({
    required this.id,
    required this.mediaType,
    required this.takenAtMs,
    this.durationMs,
    this.thumbUrl,
    this.previewUrl,
    this.liveUrl,
    this.thumbhash,
    this.width,
    this.height,
    required this.isFavorite,
    required this.subtypes,
    this.localIdentifier,
  });

  String id;

  /// photo / video / live_photo
  String mediaType;
  int takenAtMs;
  int? durationMs;

  /// 缩略图（360px）、大图（2048px）、Live Photo 视频的签名 URL（相对服务器地址，6~7 小时有效），还没生成时为 null
  String? thumbUrl;
  String? previewUrl;
  String? liveUrl;
  String? thumbhash;

  /// 原图尺寸（已按方向旋转），不知道时 null
  int? width;
  int? height;
  bool isFavorite;

  /// live、screenshot、hdr、panorama……
  List<String> subtypes;

  /// 这张照片在本机时的 localIdentifier（优先用本机缩略图）
  String? localIdentifier;
}

/// 照片所在的相册
class AlbumRefData {
  AlbumRefData({required this.id, required this.title});

  String id;
  String title;
}

/// 一张照片的详情（大图的“详情”）
class AssetDetailData {
  AssetDetailData({
    required this.id,
    required this.filename,
    this.fileSize,
    required this.takenAtMs,
    this.tzOffsetMinutes,
    required this.cameraMake,
    required this.cameraModel,
    required this.lensModel,
    this.fNumber,
    this.exposureTime,
    this.iso,
    this.focalLength,
    this.focalLength35,
    this.width,
    this.height,
    this.latitude,
    this.longitude,
    required this.albums,
    required this.note,
    required this.isFavorite,
  });

  String id;

  /// 原始文件名与大小（原图，Live Photo 不含视频）
  String filename;
  int? fileSize;
  int takenAtMs;

  /// 拍摄地时区（分钟），不知道时 null
  int? tzOffsetMinutes;
  String cameraMake;
  String cameraModel;
  String lensModel;

  /// EXIF：光圈、快门（秒）、ISO、焦距、等效 35mm 焦距
  double? fNumber;
  double? exposureTime;
  int? iso;
  double? focalLength;
  double? focalLength35;
  int? width;
  int? height;
  double? latitude;
  double? longitude;
  List<AlbumRefData> albums;

  /// 备注（服务端的 description；Swift 里 description 与 NSObject 冲突）
  String note;
  bool isFavorite;
}

/// 图库中一个月的照片数量
class CloudBucket {
  CloudBucket({required this.year, required this.month, required this.count});

  int year;
  int month;
  int count;
}

class CloudAssetPage {
  CloudAssetPage({required this.items, this.nextCursor});

  List<CloudAsset> items;
  String? nextCursor;
}

/// 云端相册：备份时选择目标相册
@HostApi()
abstract class CloudApi {
  @async
  List<CloudAlbum> albums();

  @async
  CloudAlbum createAlbum(String title);

  /// 重命名相册。相册不存在时抛出 not_found
  @async
  CloudAlbum renameAlbum(String albumId, String title);

  /// 删除相册（照片仍在服务端）；还没传完、要加入这个相册的照片不再加入（仍然备份）。已不存在时不报错
  @async
  void deleteAlbum(String albumId);

  /// 相册中全部照片的服务端 ID（添加照片时标出已在相册中的，含在 Web 端加入的）。相册不存在时抛出 not_found
  @async
  List<String> albumAssetIds(String albumId);

  /// 相册内容的一页（cursor 为 null 时第一页）。相册不存在时抛出 not_found
  @async
  CloudAssetPage albumAssets(String albumId, String? cursor);

  /// 图库（全部照片）每月的数量，新的月份在前
  @async
  List<CloudBucket> libraryBuckets();

  /// 图库时间线的一页，新拍的在前（cursor 为 null 时第一页）
  @async
  CloudAssetPage libraryAssets(String? cursor);

  /// 把服务端已有的照片加入相册（图库多选“添加到相册”）。相册或照片不存在时抛出 not_found；返回加入的数量
  @async
  int addAssets(String albumId, List<String> assetIds);

  /// 从相册移除（照片仍在服务端）。返回移除的数量
  @async
  int removeAssets(String albumId, List<String> assetIds);

  /// 照片详情。不存在（已删除）时抛出 not_found
  @async
  AssetDetailData assetDetail(String assetId);

  /// 收藏 / 取消收藏。有照片不存在时整批不执行，抛出 not_found；返回改动的数量
  @async
  int setFavorite(List<String> assetIds, bool favorite);

  /// 删除（进服务端的回收站，可以恢复）。有照片不存在时整批不执行，抛出 not_found；返回删除的数量
  @async
  int deleteAssets(List<String> assetIds);

  /// 从回收站恢复（删除后的“撤销”）
  @async
  int restoreAssets(List<String> assetIds);

  /// 云端图片的磁盘缓存目录（系统空间不足时可能被清理）
  String cacheDirectory();
}

// ---------------------------------------------------------------------------
// 相册
// ---------------------------------------------------------------------------

enum PhotoAuthorization { notDetermined, denied, restricted, limited, authorized }

class AlbumInfo {
  AlbumInfo({required this.id, required this.title, required this.count, this.coverId, required this.isSmart});

  String id;
  String title;
  int count;
  String? coverId;

  /// 系统分类（个人收藏、视频、截屏……），否则是用户建的相簿
  bool isSmart;
}

@HostApi()
abstract class LibraryApi {
  PhotoAuthorization authorization();

  /// 授权后原生自动开始备份（开着自动备份时）
  @async
  PhotoAuthorization requestAuthorization();

  /// "部分照片"时调整可见的照片
  void presentLimitedPicker();

  /// 打开系统设置中本 App 的页面
  void openSettings();

  @async
  List<AlbumInfo> albums();

  /// 方形缩略图（相簿封面、网格），JPEG；本机没有时返回 null
  @async
  Uint8List? thumbnail(String localIdentifier, int side);

  /// 大图：长边不超过 maxSide，不裁剪，JPEG；本机没有原图（在 iCloud）时返回 null
  @async
  Uint8List? image(String localIdentifier, int maxSide);
}

// ---------------------------------------------------------------------------
// 诊断
// ---------------------------------------------------------------------------

@HostApi()
abstract class DiagnosticsApi {
  @async
  String logText();

  String logFilePath();

  @async
  void clearLog();

  String appVersion();

  /// 用系统的分享面板分享日志文件（存到“文件”、隔空投送、发消息……）
  @async
  void shareLog();
}

// ---------------------------------------------------------------------------
// 界面偏好（网格每行几张等，存在 UserDefaults；与备份无关的设置）
// ---------------------------------------------------------------------------

@HostApi()
abstract class PreferencesApi {
  int? intValue(String key);

  void setIntValue(String key, int value);
}

// ---------------------------------------------------------------------------
// 原生推送
// ---------------------------------------------------------------------------

@FlutterApi()
abstract class NativeEvents {
  /// 备份进行中每秒最多 2 次；没有变化不推送
  void onSnapshot(BackupSnapshot snapshot);

  /// 会话失效（null）或服务器地址切换
  void onSessionChanged(SessionInfo? session);

  /// 回到前台时相册权限可能已在系统设置中改变
  void onAuthorizationChanged(PhotoAuthorization authorization);
}
