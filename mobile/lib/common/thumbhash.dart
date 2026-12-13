import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';

/// ThumbHash 解码，逐行移植官方 JS 包的 `thumbHashToRGBA`（与 Web 前端、服务端编码器同一版本，
/// 测试用 tests/data/thumbhash_vectors.json 中官方包的解码结果逐字节比对）。
class ThumbHashPixels {
  const ThumbHashPixels(this.width, this.height, this.rgba);

  final int width;
  final int height;

  /// 未预乘的 RGBA
  final Uint8List rgba;
}

ThumbHashPixels thumbHashToRgba(Uint8List hash) {
  const pi = math.pi;
  final header24 = hash[0] | (hash[1] << 8) | (hash[2] << 16);
  final header16 = hash[3] | (hash[4] << 8);
  final lDc = (header24 & 63) / 63;
  final pDc = ((header24 >> 6) & 63) / 31.5 - 1;
  final qDc = ((header24 >> 12) & 63) / 31.5 - 1;
  final lScale = ((header24 >> 18) & 31) / 31;
  final hasAlpha = (header24 >> 23) != 0;
  final pScale = ((header16 >> 3) & 63) / 63;
  final qScale = ((header16 >> 9) & 63) / 63;
  final isLandscape = (header16 >> 15) != 0;
  final lx = math.max(3, isLandscape ? (hasAlpha ? 5 : 7) : header16 & 7);
  final ly = math.max(3, isLandscape ? header16 & 7 : (hasAlpha ? 5 : 7));
  final aDc = hasAlpha ? (hash[5] & 15) / 15 : 1.0;
  final aScale = (hash[5] >> 4) / 15;

  // 各通道的 AC 系数（饱和度放大 1.25 倍，补偿量化）
  final acStart = hasAlpha ? 6 : 5;
  var acIndex = 0;
  List<double> decodeChannel(int nx, int ny, double scale) {
    final ac = <double>[];
    for (var cy = 0; cy < ny; cy++) {
      for (var cx = cy > 0 ? 0 : 1; cx * ny < nx * (ny - cy); cx++) {
        ac.add((((hash[acStart + (acIndex >> 1)] >> ((acIndex & 1) << 2)) & 15) / 7.5 - 1) * scale);
        acIndex++;
      }
    }
    return ac;
  }

  final lAc = decodeChannel(lx, ly, lScale);
  final pAc = decodeChannel(3, 3, pScale * 1.25);
  final qAc = decodeChannel(3, 3, qScale * 1.25);
  final aAc = hasAlpha ? decodeChannel(5, 5, aScale) : const <double>[];

  final ratio = thumbHashAspectRatio(hash);
  final w = _jsRound(ratio > 1 ? 32 : 32 * ratio);
  final h = _jsRound(ratio > 1 ? 32 / ratio : 32);
  final rgba = Uint8List(w * h * 4);
  final fx = List<double>.filled(math.max(lx, hasAlpha ? 5 : 3), 0);
  final fy = List<double>.filled(math.max(ly, hasAlpha ? 5 : 3), 0);
  for (var y = 0, i = 0; y < h; y++) {
    for (var x = 0; x < w; x++, i += 4) {
      var l = lDc, p = pDc, q = qDc, a = aDc;
      for (var cx = 0; cx < fx.length; cx++) {
        fx[cx] = math.cos(pi / w * (x + 0.5) * cx);
      }
      for (var cy = 0; cy < fy.length; cy++) {
        fy[cy] = math.cos(pi / h * (y + 0.5) * cy);
      }
      for (var cy = 0, j = 0; cy < ly; cy++) {
        final fy2 = fy[cy] * 2;
        for (var cx = cy > 0 ? 0 : 1; cx * ly < lx * (ly - cy); cx++, j++) {
          l += lAc[j] * fx[cx] * fy2;
        }
      }
      for (var cy = 0, j = 0; cy < 3; cy++) {
        final fy2 = fy[cy] * 2;
        for (var cx = cy > 0 ? 0 : 1; cx < 3 - cy; cx++, j++) {
          final f = fx[cx] * fy2;
          p += pAc[j] * f;
          q += qAc[j] * f;
        }
      }
      if (hasAlpha) {
        for (var cy = 0, j = 0; cy < 5; cy++) {
          final fy2 = fy[cy] * 2;
          for (var cx = cy > 0 ? 0 : 1; cx < 5 - cy; cx++, j++) {
            a += aAc[j] * fx[cx] * fy2;
          }
        }
      }
      final b = l - 2 / 3 * p;
      final r = (3 * l - b + q) / 2;
      final g = r - q;
      rgba[i] = _toByte(r);
      rgba[i + 1] = _toByte(g);
      rgba[i + 2] = _toByte(b);
      rgba[i + 3] = _toByte(a);
    }
  }
  return ThumbHashPixels(w, h, rgba);
}

/// 宽高比的近似值（官方 thumbHashToApproximateAspectRatio）
double thumbHashAspectRatio(Uint8List hash) {
  final header = hash[3];
  final hasAlpha = (hash[2] & 0x80) != 0;
  final isLandscape = (hash[4] & 0x80) != 0;
  final lx = isLandscape ? (hasAlpha ? 5 : 7) : header & 7;
  final ly = isLandscape ? header & 7 : (hasAlpha ? 5 : 7);
  return lx / ly;
}

/// JS 的 Math.round：.5 向正无穷取整
int _jsRound(double v) => (v + 0.5).floor();

/// 写入 Uint8Array 的效果：max(0, 255 * min(1, v)) 后截断小数
int _toByte(double v) {
  final scaled = math.max(0.0, 255 * math.min(1.0, v));
  return scaled.isNaN ? 0 : scaled.toInt();
}

/// 把 base64 的 ThumbHash 显示成图片（模糊的占位图）。同一个 hash 只解码一次（Flutter 的图片缓存按 key 缓存）
@immutable
class ThumbHashImage extends ImageProvider<ThumbHashImage> {
  const ThumbHashImage(this.base64);

  final String base64;

  @override
  Future<ThumbHashImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(ThumbHashImage key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(_load());

  Future<ImageInfo> _load() async {
    final pixels = thumbHashToRgba(base64Decode(base64));
    final buffer = await ui.ImmutableBuffer.fromUint8List(pixels.rgba);
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: pixels.width,
      height: pixels.height,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final codec = await descriptor.instantiateCodec();
    final frame = await codec.getNextFrame();
    descriptor.dispose();
    buffer.dispose();
    return ImageInfo(image: frame.image);
  }

  @override
  bool operator ==(Object other) => other is ThumbHashImage && other.base64 == base64;

  @override
  int get hashCode => base64.hashCode;
}
