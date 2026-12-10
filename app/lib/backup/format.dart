import '../native/bridge.dart';

/// 备份页显示的文字（纯函数，便于测试）

String phaseText(BackupSnapshot s) {
  switch (s.phase) {
    case BackupPhase.idle:
      final remaining = s.counts.pending + s.counts.inFlight + s.counts.failed;
      if (s.counts.total > 0 && remaining == 0) return '全部照片已备份';
      if (s.uploads.isNotEmpty) return '正在后台上传';
      return s.finishedAtMs == null ? '尚未开始备份' : '备份已停止';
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

/// 已备份（含服务器上已有而跳过的）占全部的比例
double progressFraction(BackupCounts c) {
  if (c.total == 0) return 0;
  return ((c.done + c.skipped) / c.total).clamp(0.0, 1.0);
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
