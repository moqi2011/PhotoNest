import 'package:flutter_test/flutter_test.dart';
import 'package:photonest/backup/speed.dart';
import 'package:photonest/native/bridge.dart';

UploadProgress upload(String id, int done, {int total = 10, int bytes = 10000000}) =>
    UploadProgress(id: id, title: id, chunksDone: done, chunksTotal: total, bytes: bytes);

void main() {
  test('按完成的分片估算速度；传完的会话消失时不算倒退；没有上传时清零', () {
    final meter = SpeedMeter();
    final t0 = DateTime(2026, 12, 13, 12);
    meter.add([upload('a', 0)], t0);
    expect(meter.bytesPerSecond, isNull);
    meter.add([upload('a', 2)], t0.add(const Duration(seconds: 1))); // 2 MB
    expect(meter.bytesPerSecond, 2000000);
    // a 传完消失，b 开始并传了 1 MB
    meter.add([upload('b', 0)], t0.add(const Duration(seconds: 2)));
    meter.add([upload('b', 1)], t0.add(const Duration(seconds: 4)));
    expect(meter.bytesPerSecond, 3000000 / 4);
    meter.add([], t0.add(const Duration(seconds: 5)));
    expect(meter.bytesPerSecond, isNull);
  });

  test('只取最近 10 秒', () {
    final meter = SpeedMeter();
    final t0 = DateTime(2026, 12, 13, 12);
    meter.add([upload('a', 0, total: 100)], t0);
    meter.add([upload('a', 50, total: 100)], t0.add(const Duration(seconds: 1))); // 一开始很快
    for (var s = 2; s <= 30; s++) {
      meter.add([upload('a', 50, total: 100)], t0.add(Duration(seconds: s))); // 之后停住
    }
    expect(meter.bytesPerSecond, 0);
  });
}
