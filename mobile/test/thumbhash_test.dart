import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:photonest/common/thumbhash.dart';

/// 与官方 JS 包的解码结果逐字节比对。向量由 scripts/gen-thumbhash-vectors.sh 生成（仓库的 tests/data/，
/// 测试镜像里复制到同样的相对位置）
void main() {
  final vectors = jsonDecode(File('../tests/data/thumbhash_vectors.json').readAsStringSync()) as Map<String, dynamic>;
  for (final c in (vectors['cases'] as List).cast<Map<String, dynamic>>()) {
    test('解码与官方包一致：${c['name']}', () {
      final decoded = c['decoded'] as Map<String, dynamic>;
      final expected = ZLibCodec().decode(base64Decode(decoded['rgba_deflate_b64'] as String));
      final pixels = thumbHashToRgba(base64Decode(c['thumbhash_b64'] as String));
      expect((pixels.width, pixels.height), (decoded['w'], decoded['h']));
      expect(pixels.rgba, expected);
    });
  }
}
