import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:photonest/common/image_store.dart';

void main() {
  late Directory directory;
  late List<String> fetched;
  late ImageStore store;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('image-store');
    fetched = [];
    store = ImageStore(
      Future.value(directory.path),
      fetch: (url) async {
        fetched.add(url);
        return Uint8List.fromList(url.codeUnits);
      },
      maxBytes: 100,
    );
  });

  tearDown(() => directory.delete(recursive: true));

  test('以资产 id + 类型为键：签名 URL 变了不重复下载；缩略图与大图分开缓存', () async {
    await store.bytes('a', ImageKind.thumb, 'http://s/m/d/x?e=1&s=1');
    final again = await store.bytes('a', ImageKind.thumb, 'http://s/m/d/x?e=2&s=2');
    expect(String.fromCharCodes(again), 'http://s/m/d/x?e=1&s=1');
    await store.bytes('a', ImageKind.preview, 'http://s/m/d/y');
    expect(fetched, ['http://s/m/d/x?e=1&s=1', 'http://s/m/d/y']);
    expect(await store.cached('a', ImageKind.preview), isNotNull);
    expect(await store.cached('b', ImageKind.thumb), isNull);
  });

  test('同时请求同一张只下载一次', () async {
    await Future.wait([for (var i = 0; i < 5; i++) store.bytes('a', ImageKind.thumb, 'http://s/a')]);
    expect(fetched, ['http://s/a']);
  });

  test('下载失败不留下缓存文件，下次重新下载', () async {
    var fail = true;
    final flaky = ImageStore(
      Future.value(directory.path),
      fetch: (url) async {
        if (fail) throw const HttpException('失败');
        return Uint8List.fromList([1]);
      },
    );
    await expectLater(flaky.bytes('a', ImageKind.thumb, 'u'), throwsA(isA<HttpException>()));
    expect(await flaky.cached('a', ImageKind.thumb), isNull);
    fail = false;
    expect(await flaky.bytes('a', ImageKind.thumb, 'u'), [1]);
  });

  test('超过上限时删掉最久没用的', () async {
    for (final id in ['old', 'mid', 'new']) {
      await store.bytes(id, ImageKind.thumb, 'x' * 40); // 每个 40 字节
      final file = File('${directory.path}/thumb/$id');
      await file.setLastModified(DateTime(2026, 1, id == 'old' ? 1 : (id == 'mid' ? 2 : 3)));
    }
    await store.trim(); // 120 > 100：删到上限的 80% 为止
    expect(await store.cached('old', ImageKind.thumb), isNull);
    expect(await store.cached('mid', ImageKind.thumb), isNotNull);
    expect(await store.cached('new', ImageKind.thumb), isNotNull);
  });
}
