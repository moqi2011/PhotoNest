import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';

/// 派生文件的类型：缩略图（360px）、大图（2048px）
enum ImageKind { thumb, preview }

/// 云端图片的磁盘缓存（文档 07 第 5.1 节）：以“资产 id + 派生类型”为键，不用 URL——签名 URL 的 `e=`、`s=`
/// 每次列表请求都会变，以 URL 为键会反复下载。内存缓存由 Flutter 的 ImageCache 按 [CloudImage] 的键负责。
///
/// 同一张同时被请求多次时只下载一次。磁盘总量超过 [maxBytes] 时启动后清理最久没用的（系统空间不足时也会清缓存目录）。
class ImageStore {
  ImageStore(this._directory, {Future<Uint8List> Function(String url)? fetch, this.maxBytes = 800 << 20})
    : _fetch = fetch ?? _httpGet;

  final Future<String> _directory;
  final Future<Uint8List> Function(String url) _fetch;
  final int maxBytes;
  final _inFlight = <String, Future<Uint8List>>{};

  String _name(String assetId, ImageKind kind) => '${kind.name}/$assetId';

  /// 已缓存的直接读；否则从 [url] 下载并写入缓存
  Future<Uint8List> bytes(String assetId, ImageKind kind, String url) {
    final name = _name(assetId, kind);
    if (_inFlight[name] case final pending?) return pending;
    final future = _load(name, url);
    _inFlight[name] = future;
    // 完成（含失败）后立即移除：失败的下次重新下载
    future.whenComplete(() => _inFlight.remove(name)).ignore();
    return future;
  }

  Future<Uint8List> _load(String name, String url) async {
    final file = File('${await _directory}/$name');
    if (await file.exists()) {
      // 更新修改时间：清理时按它判断最近是否用过
      unawaited(file.setLastModified(DateTime.now()).catchError((_) {}));
      return file.readAsBytes();
    }
    final data = await _fetch(url);
    await file.parent.create(recursive: true);
    // 先写临时文件再改名，被杀掉时不会留下半个文件
    final temporary = File('${file.path}.part');
    await temporary.writeAsBytes(data, flush: true);
    await temporary.rename(file.path);
    return data;
  }

  /// 已缓存时返回，不下载（大图先显示缓存的缩略图）
  Future<Uint8List?> cached(String assetId, ImageKind kind) async {
    final file = File('${await _directory}/${_name(assetId, kind)}');
    return await file.exists() ? file.readAsBytes() : null;
  }

  /// 总量超过上限时删掉最久没用的，直到降到上限的 80%
  Future<void> trim() async {
    final root = Directory(await _directory);
    if (!await root.exists()) return;
    final files = <(File, FileStat)>[];
    var total = 0;
    await for (final entity in root.list(recursive: true)) {
      if (entity is! File) continue;
      final stat = await entity.stat();
      files.add((entity, stat));
      total += stat.size;
    }
    if (total <= maxBytes) return;
    files.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
    for (final (file, stat) in files) {
      if (total <= maxBytes * 0.8) break;
      try {
        await file.delete();
        total -= stat.size;
      } on FileSystemException {
        // 正在被读取或已被系统清理
      }
    }
  }

  static Future<Uint8List> _httpGet(String url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.getUrl(Uri.parse(url));
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('下载图片失败：${response.statusCode}', uri: Uri.parse(url));
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response) {
        builder.add(chunk);
      }
      return builder.takeBytes();
    } finally {
      client.close();
    }
  }
}

/// 云端照片的一个派生文件。键是（资产 id，类型）：URL 变了不算另一张图
@immutable
class CloudImage extends ImageProvider<CloudImage> {
  const CloudImage(this.store, this.assetId, this.kind, this.url);

  final ImageStore store;
  final String assetId;
  final ImageKind kind;
  final String url;

  @override
  Future<CloudImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(CloudImage key, ImageDecoderCallback decode) => MultiFrameImageStreamCompleter(
    codec: store.bytes(assetId, kind, url).then((data) => ui.ImmutableBuffer.fromUint8List(data)).then(decode),
    scale: 1,
    debugLabel: '$assetId/${kind.name}',
  );

  @override
  bool operator ==(Object other) => other is CloudImage && other.assetId == assetId && other.kind == kind;

  @override
  int get hashCode => Object.hash(assetId, kind);
}
