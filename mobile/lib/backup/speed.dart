import '../native/bridge.dart';

/// 按原生推送的上传进度估算上传速度：每个上传会话已传的字节（按完成的分片估算）的增量累加，
/// 取最近 [window] 内的平均。传完的会话从列表中消失时不算倒退。
class SpeedMeter {
  SpeedMeter({this.window = const Duration(seconds: 10)});

  final Duration window;
  final _sent = <String, int>{};
  final _samples = <(DateTime, int)>[];
  var _total = 0;

  void add(List<UploadProgress> uploads, DateTime now) {
    if (uploads.isEmpty) {
      _sent.clear();
      _samples.clear();
      return;
    }
    for (final u in uploads) {
      final bytes = u.bytes;
      if (bytes == null || u.chunksTotal == 0) continue;
      final sent = bytes * u.chunksDone ~/ u.chunksTotal;
      final before = _sent[u.id];
      if (before != null && sent > before) _total += sent - before;
      _sent[u.id] = sent;
    }
    _sent.removeWhere((id, _) => !uploads.any((u) => u.id == id));
    _samples.add((now, _total));
    // 留一个窗口外的样本作为起点
    while (_samples.length > 2 && now.difference(_samples[1].$1) > window) {
      _samples.removeAt(0);
    }
  }

  /// 每秒字节数；样本不到 1 秒时 null
  double? get bytesPerSecond {
    if (_samples.length < 2) return null;
    final (start, from) = _samples.first;
    final (end, to) = _samples.last;
    final seconds = end.difference(start).inMilliseconds / 1000;
    if (seconds < 1) return null;
    return (to - from) / seconds;
  }
}
