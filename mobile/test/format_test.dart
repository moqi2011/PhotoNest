import 'package:flutter_test/flutter_test.dart';
import 'package:photonest/albums/tiles.dart' show formatDuration;
import 'package:photonest/backup/format.dart';
import 'package:photonest/native/bridge.dart';

BackupCounts counts({
  int total = 0,
  int done = 0,
  int skipped = 0,
  int pending = 0,
  int failed = 0,
  int notSelected = 0,
  int? selected,
}) => BackupCounts(
  total: total,
  done: done,
  skipped: skipped,
  pending: pending,
  inFlight: 0,
  failed: failed,
  notSelected: notSelected,
  // 默认：没选的以外都是选中要备份的
  selected: selected ?? total - notSelected,
  doneBytes: 0,
);

BackupSnapshot snapshot(
  BackupPhase phase, {
  BackupCounts? c,
  List<UploadProgress> uploads = const [],
  String? item,
  String? reason,
  int? finishedAtMs,
}) => BackupSnapshot(
  phase: phase,
  isRunning: phase != BackupPhase.idle,
  counts: c ?? counts(),
  uploads: uploads,
  currentItem: item,
  pauseReason: reason,
  finishedAtMs: finishedAtMs,
);

void main() {
  group('阶段文字', () {
    test('空闲时区分：全部已备份、后台上传中、尚未开始、已停止', () {
      expect(phaseText(snapshot(BackupPhase.idle, c: counts(total: 3, done: 2, skipped: 1))), '全部照片已备份');
      expect(
        phaseText(snapshot(BackupPhase.idle, c: counts(total: 5, done: 3, notSelected: 2, selected: 1))),
        '选中的照片已全部备份',
      );
      expect(
        phaseText(snapshot(BackupPhase.idle, c: counts(total: 5, done: 3, notSelected: 2, selected: 0))),
        '选择照片开始备份',
      );
      expect(
        phaseText(
          snapshot(
            BackupPhase.idle,
            c: counts(total: 3, pending: 3),
            uploads: [UploadProgress(id: 'u', title: 'a', chunksDone: 1, chunksTotal: 2)],
          ),
        ),
        '正在后台上传',
      );
      expect(phaseText(snapshot(BackupPhase.idle)), '尚未开始备份');
      expect(phaseText(snapshot(BackupPhase.idle, c: counts(total: 3, pending: 3), finishedAtMs: 1)), '备份已停止');
      // 跑完一轮只剩失败的：不算全部完成，也不是被停止
      expect(
        phaseText(snapshot(BackupPhase.idle, c: counts(total: 3, done: 2, failed: 1), finishedAtMs: 1)),
        '备份完成，1 项失败',
      );
      expect(
        phaseText(snapshot(BackupPhase.idle, c: counts(total: 4, done: 2, pending: 1, failed: 1), finishedAtMs: 1)),
        '备份已停止',
      );
    });

    test('进行中显示当前文件与暂停原因', () {
      expect(phaseText(snapshot(BackupPhase.exporting, item: 'IMG_0001.HEIC')), '正在准备 IMG_0001.HEIC');
      expect(phaseText(snapshot(BackupPhase.paused, reason: '仅在充电时备份')), '仅在充电时备份');
      expect(phaseText(snapshot(BackupPhase.checking)), '正在与服务器核对…');
    });
  });

  test('进度：选中要备份的当中，已备份与跳过的都算完成', () {
    expect(progressFraction(counts()), 0);
    expect(progressFraction(counts(total: 4, done: 1, skipped: 1, pending: 2)), 0.5);
    expect(progressFraction(counts(total: 10, done: 6, pending: 1, notSelected: 3, selected: 2)), 0.5);
  });

  test('字节数', () {
    expect(formatBytes(512), '512 B');
    expect(formatBytes(1500), '1.50 KB');
    expect(formatBytes(1087993580), '1.09 GB');
    expect(formatBytes(250000000), '250 MB');
  });

  test('备份范围：全部照片、一个相簿显示名称、多个显示数量', () {
    final albums = [
      AlbumInfo(id: 'a', title: '旅行', count: 1, isSmart: false),
      AlbumInfo(id: 'b', title: '截屏', count: 2, isSmart: true),
    ];
    expect(scopeText(BackupScopeData(allPhotos: true, albumIds: ['a']), albums), '全部照片');
    expect(scopeText(BackupScopeData(allPhotos: false, albumIds: ['a']), albums), '旅行');
    expect(scopeText(BackupScopeData(allPhotos: false, albumIds: ['a']), null), '1 个相簿');
    expect(scopeText(BackupScopeData(allPhotos: false, albumIds: ['a', 'b', 'a']), albums), '2 个相簿');
    expect(scopeText(BackupScopeData(allPhotos: false, albumIds: []), albums), '未选择相簿');
  });

  test('失败项目的重试说明', () {
    final now = DateTime(2026, 12, 9, 18);
    FailedItem item(Duration? wait) => FailedItem(
      localIdentifier: 'x',
      failures: 3,
      retryAtMs: wait == null ? null : now.add(wait).millisecondsSinceEpoch,
    );
    expect(retryText(item(null), now), '已失败 3 次，不再自动重试');
    expect(retryText(item(const Duration(seconds: 20)), now), '即将自动重试（已失败 3 次）');
    expect(retryText(item(const Duration(seconds: -5)), now), '即将自动重试（已失败 3 次）');
    expect(retryText(item(const Duration(minutes: 4, seconds: 59)), now), '5 分钟后自动重试（已失败 3 次）');
    expect(retryText(item(const Duration(minutes: 59, seconds: 30)), now), '1 小时后自动重试（已失败 3 次）');
    expect(retryText(item(const Duration(hours: 2)), now), '2 小时后自动重试（已失败 3 次）');
    expect(retryText(item(const Duration(days: 2)), now), '2026-12-11 18:00 自动重试（已失败 3 次）');
  });

  test('网格上方状态行的补充', () {
    expect(statusDetails(counts(total: 5, done: 4, skipped: 1)), '已备份 5 / 5');
    expect(statusDetails(counts(total: 5, done: 3, notSelected: 2)), '已备份 3 / 5');
    expect(statusDetails(counts(total: 5, done: 2, pending: 2, failed: 1)), '剩余 2 · 1 项失败');
    expect(statusDetails(counts(total: 5, done: 4, failed: 1)), '');
    expect(statusDetails(counts()), '');
  });

  test('视频时长', () {
    expect(formatDuration(400), '0:00');
    expect(formatDuration(7400), '0:07');
    expect(formatDuration(750000), '12:30');
    expect(formatDuration(3723000), '1:02:03');
  });
}
