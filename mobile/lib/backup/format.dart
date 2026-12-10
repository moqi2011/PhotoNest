import '../native/bridge.dart';

/// 备份页显示的文字（纯函数，便于测试）

String phaseText(BackupSnapshot s) {
  switch (s.phase) {
    case BackupPhase.idle:
      final c = s.counts;
      final remaining = c.pending + c.inFlight + c.failed;
      if (c.total > 0 && remaining == 0) {
        if (c.notSelected == 0) return '全部照片已备份';
        return c.selected > 0 ? '选中的照片已全部备份' : '选择照片开始备份';
      }
      if (s.uploads.isNotEmpty) return '正在后台上传';
      if (s.finishedAtMs == null) return '尚未开始备份';
      // 跑完一轮、只剩失败的项目（会按间隔自动重试）
      if (s.counts.pending + s.counts.inFlight == 0 && s.counts.failed > 0) return '备份完成，${s.counts.failed} 项失败';
      return '备份已停止';
    case BackupPhase.scanning:
      return '正在扫描相册…';
    case BackupPhase.checking:
      return '正在与服务器核对…';
    case BackupPhase.exporting:
      return s.currentItem == null ? '正在准备照片…' : '正在准备 ${s.currentItem}';
    case BackupPhase.uploading:
      return '正在上传…';
    case BackupPhase.paused:
      return s.pauseReason ?? '已暂停';
  }
}

/// 选了要备份的当中已处理完的比例
double progressFraction(BackupCounts c) {
  if (c.selected == 0) return 0;
  final remaining = c.pending + c.inFlight + c.failed;
  return ((c.selected - remaining) / c.selected).clamp(0.0, 1.0);
}

String formatBytes(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1000 && unit < units.length - 1) {
    value /= 1000;
    unit += 1;
  }
  if (unit == 0) return '$bytes B';
  final digits = value >= 100 ? 0 : (value >= 10 ? 1 : 2);
  return '${value.toStringAsFixed(digits)} ${units[unit]}';
}

/// 2026-12-09 18:05 这样的本地时间
String formatTime(int millis) {
  final t = DateTime.fromMillisecondsSinceEpoch(millis);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

/// 备份范围的简短描述：全部照片，或所选相簿（一个时显示名称）
String scopeText(BackupScopeData scope, List<AlbumInfo>? albums) {
  if (scope.allPhotos) return '全部照片';
  final ids = scope.albumIds.toSet();
  if (ids.isEmpty) return '未选择相簿';
  if (ids.length == 1 && albums != null) {
    for (final album in albums) {
      if (album.id == ids.first) return album.title;
    }
  }
  return '${ids.length} 个相簿';
}

String authorizationText(PhotoAuthorization authorization) => switch (authorization) {
  PhotoAuthorization.notDetermined => '尚未授权',
  PhotoAuthorization.denied => '不允许',
  PhotoAuthorization.restricted => '受限制',
  PhotoAuthorization.limited => '部分照片',
  PhotoAuthorization.authorized => '所有照片',
};

/// 失败项目的重试说明，例如“5 分钟后自动重试（已失败 2 次）”
String retryText(FailedItem item, DateTime now) {
  final retryAt = item.retryAtMs;
  if (retryAt == null) return '已失败 ${item.failures} 次，不再自动重试';
  final wait = DateTime.fromMillisecondsSinceEpoch(retryAt).difference(now);
  final String when;
  if (wait.inSeconds < 60) {
    when = '即将';
  } else if (wait.inSeconds <= 59 * 60) {
    when = '${(wait.inSeconds / 60).ceil()} 分钟后'; // 向上取整：4 分 59 秒显示为 5 分钟
  } else if (wait.inMinutes < 23 * 60 + 30) {
    when = '${(wait.inMinutes / 60).round()} 小时后';
  } else {
    when = '${formatTime(retryAt)} ';
  }
  return '$when自动重试（已失败 ${item.failures} 次）';
}

/// 相册网格中一项的状态
String itemStateText(ItemBackupState state) => switch (state) {
  ItemBackupState.notSelected => '未备份',
  ItemBackupState.queued => '等待上传',
  ItemBackupState.inFlight => '正在备份',
  ItemBackupState.done => '已备份',
  ItemBackupState.failed => '备份失败',
  ItemBackupState.skipped => '服务器上已彻底删除，不再备份',
};

/// 网格上方状态行的补充：剩余、失败数量；没有要上传的时显示已备份多少。
/// 只剩失败的项目时 [phaseText] 已经说了失败数量，不重复。
String statusDetails(BackupCounts c) {
  final remaining = c.pending + c.inFlight;
  if (remaining == 0 && c.failed == 0) return c.total == 0 ? '' : '已备份 ${c.done + c.skipped} / ${c.total}';
  if (remaining == 0) return '';
  return ['剩余 $remaining', if (c.failed > 0) '${c.failed} 项失败'].join(' · ');
}
