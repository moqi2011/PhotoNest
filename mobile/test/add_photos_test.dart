import 'package:flutter_test/flutter_test.dart';
import 'package:photonest/albums/add_photos_sheet.dart';

void main() {
  test('添加照片的日期标题：今天、昨天，今年的不带年份', () {
    final now = DateTime(2026, 12, 13, 9);
    expect(formatDay('2026-12-13', now), '今天');
    expect(formatDay('2026-12-12', now), '昨天');
    expect(formatDay('2026-12-09', now), '12月9日 周三');
    expect(formatDay('2025-01-01', now), '2025年1月1日 周三');
    expect(formatDay(null, now), '日期未知');
  });
}
