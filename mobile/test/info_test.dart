import 'package:flutter_test/flutter_test.dart';
import 'package:photonest/native/bridge.dart';
import 'package:photonest/viewer/info.dart';

AssetDetailData detail({double? f, double? exposure, int? iso, double? focal, double? focal35}) => AssetDetailData(
  id: 'a',
  filename: 'IMG_0001.HEIC',
  takenAtMs: 0,
  cameraMake: '',
  cameraModel: '',
  lensModel: '',
  fNumber: f,
  exposureTime: exposure,
  iso: iso,
  focalLength: focal,
  focalLength35: focal35,
  albums: [],
  note: '',
  isFavorite: false,
);

void main() {
  test('拍摄时间按拍摄地时区显示', () {
    // 2026-10-03 00:21 UTC = 北京时间 08:21，周六
    final ms = DateTime.utc(2026, 10, 3, 0, 21).millisecondsSinceEpoch;
    expect(formatTakenAt(ms, 480), ('2026年10月3日 周六 08:21', 'GMT+8'));
    expect(formatTakenAt(ms, -330).$2, 'GMT-5:30');
    expect(formatTakenAt(ms, null).$2, isNull);
  });

  test('拍摄参数：光圈、快门、ISO、焦距（优先等效焦距）', () {
    expect(exposureSummary(detail(f: 1.78, exposure: 1 / 120, iso: 50, focal: 6.765, focal35: 24)), [
      'ƒ/1.78',
      '1/120 s',
      'ISO 50',
      '24 mm',
    ]);
    expect(exposureSummary(detail(f: 2.0, exposure: 2, focal: 6.8)), ['ƒ/2', '2 s', '6.8 mm']);
    expect(exposureSummary(detail()), isEmpty);
    expect(formatExposure(0.5), '0.5 s');
  });

  test('尺寸、坐标、相机名', () {
    expect(formatDimensions(4032, 3024), '4032 × 3024 · 12.2 MP');
    expect(formatDimensions(640, 480), '640 × 480');
    expect(formatDimensions(null, 480), '');
    expect(formatCoordinates(31.23041, -121.47372), '31.2304° N, 121.4737° W');
    expect(cameraName('Apple', 'iPhone 16 Pro'), 'Apple iPhone 16 Pro');
    expect(cameraName('Canon', 'Canon EOS R6'), 'Canon EOS R6');
    expect(cameraName('', 'X100V'), 'X100V');
  });
}
