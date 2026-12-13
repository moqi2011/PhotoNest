import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backup/format.dart' show formatBytes;
import '../common/group.dart';
import '../common/theme.dart';
import '../native/bridge.dart';
import '../state.dart';

// 详情的显示格式，与 Web 的 src/viewer/info.ts 一致

const _weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

/// 按拍摄地时区显示拍摄时间：(“2026年10月3日 周六 08:21”, “GMT+8”)；时区未知时按手机的时区，不显示时区
(String, String?) formatTakenAt(int takenAtMs, int? tzOffsetMinutes) {
  final utc = DateTime.fromMillisecondsSinceEpoch(takenAtMs, isUtc: true);
  final t = tzOffsetMinutes == null ? utc.toLocal() : utc.add(Duration(minutes: tzOffsetMinutes));
  String two(int n) => n.toString().padLeft(2, '0');
  final text = '${t.year}年${t.month}月${t.day}日 ${_weekdays[t.weekday - 1]} ${two(t.hour)}:${two(t.minute)}';
  return (text, tzOffsetMinutes == null ? null : formatOffset(tzOffsetMinutes));
}

String formatOffset(int minutes) {
  final sign = minutes < 0 ? '-' : '+';
  final abs = minutes.abs();
  final m = abs % 60;
  return 'GMT$sign${abs ~/ 60}${m == 0 ? '' : ':${m.toString().padLeft(2, '0')}'}';
}

/// 0.008333 → “1/120 s”；0.5 → “0.5 s”；2 → “2 s”
String formatExposure(double seconds) {
  if (seconds <= 0) return '';
  if (seconds < 0.5) return '1/${(1 / seconds).round()} s';
  return '${_trim(seconds.toStringAsFixed(1))} s';
}

/// 光圈、快门、ISO、焦距（优先等效 35mm 焦距）
List<String> exposureSummary(AssetDetailData d) => [
  if (d.fNumber case final f? when f > 0) 'ƒ/${_trim(f.toStringAsFixed(2))}',
  if (d.exposureTime case final e? when e > 0) formatExposure(e),
  if (d.iso case final iso? when iso > 0) 'ISO $iso',
  if (d.focalLength35 case final f? when f > 0)
    '${_trim(f.toStringAsFixed(0))} mm'
  else if (d.focalLength case final f? when f > 0)
    '${_trim(f.toStringAsFixed(1))} mm',
];

/// 4032×3024 → “4032 × 3024 · 12.2 MP”
String formatDimensions(int? width, int? height) {
  if (width == null || height == null || width == 0 || height == 0) return '';
  final mp = width * height / 1000000;
  return mp >= 1 ? '$width × $height · ${mp.toStringAsFixed(1)} MP' : '$width × $height';
}

/// “31.2304° N, 121.4737° E”
String formatCoordinates(double lat, double lon) =>
    '${lat.abs().toStringAsFixed(4)}° ${lat >= 0 ? 'N' : 'S'}, ${lon.abs().toStringAsFixed(4)}° ${lon >= 0 ? 'E' : 'W'}';

/// “Apple” + “iPhone 16 Pro” → “Apple iPhone 16 Pro”；型号已含厂商名时不重复
String cameraName(String make, String model) {
  if (make.isEmpty) return model;
  if (model.isEmpty) return make;
  return model.toLowerCase().startsWith(make.toLowerCase()) ? model : '$make $model';
}

/// 去掉小数末尾的 0：“1.80” → “1.8”，“2.0” → “2”
String _trim(String number) =>
    number.contains('.') ? number.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '') : number;

/// 照片详情（每次打开时向服务端读取）
final assetDetailProvider = FutureProvider.autoDispose.family<AssetDetailData, String>(
  (ref, assetId) => ref.watch(nativeProvider).cloud.assetDetail(assetId),
);

/// 从底部上拉的详情：拍摄时间、相机与参数、文件、位置、所在相册
Future<void> showAssetInfo(BuildContext context, String assetId) => showCupertinoSheet<void>(
  context: context,
  showDragHandle: true,
  scrollableBuilder: (context, controller) => AssetInfoSheet(assetId: assetId, controller: controller),
);

class AssetInfoSheet extends ConsumerWidget {
  const AssetInfoSheet({super.key, required this.assetId, this.controller});

  final String assetId;
  final ScrollController? controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = ref.watch(assetDetailProvider(assetId));
    return CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(
        automaticallyImplyLeading: false,
        middle: const Text('详情'),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: () => Navigator.pop(context),
          child: const Text('完成', style: TextStyle(fontWeight: FontWeight.w600)),
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: detail.when(
          loading: () => const Center(child: CupertinoActivityIndicator()),
          error: (error, _) =>
              EmptyState(icon: CupertinoIcons.exclamationmark_triangle, title: '读取详情失败', message: errorText(error)),
          data: (d) => _content(context, d),
        ),
      ),
    );
  }

  Widget _content(BuildContext context, AssetDetailData d) {
    final (taken, zone) = formatTakenAt(d.takenAtMs, d.tzOffsetMinutes);
    final camera = cameraName(d.cameraMake, d.cameraModel);
    final exposure = exposureSummary(d);
    final dimensions = formatDimensions(d.width, d.height);
    return ListView(
      controller: controller,
      children: [
        Section(
          children: [
            DetailRow(title: '拍摄时间', subtitle: zone, value: taken),
            if (d.note.isNotEmpty) DetailRow(title: '备注', value: d.note),
          ],
        ),
        if (camera.isNotEmpty || exposure.isNotEmpty || d.lensModel.isNotEmpty)
          Section(
            header: '相机',
            children: [
              if (camera.isNotEmpty) DetailRow(title: '相机', value: camera),
              if (d.lensModel.isNotEmpty) DetailRow(title: '镜头', value: d.lensModel),
              if (exposure.isNotEmpty) DetailRow(title: '参数', value: exposure.join(' · ')),
            ],
          ),
        Section(
          header: '文件',
          children: [
            DetailRow(title: '文件名', value: d.filename),
            if (dimensions.isNotEmpty) DetailRow(title: '尺寸', value: dimensions),
            if (d.fileSize case final size?) DetailRow(title: '大小', value: formatBytes(size)),
          ],
        ),
        if (d.latitude case final lat?)
          if (d.longitude case final lon?)
            Section(
              header: '位置',
              footer: '长按复制坐标',
              children: [
                GestureDetector(
                  onLongPress: () {
                    Clipboard.setData(ClipboardData(text: '$lat,$lon'));
                    showToast(context, '已复制坐标');
                  },
                  child: DetailRow(title: '坐标', value: formatCoordinates(lat, lon)),
                ),
              ],
            ),
        if (d.albums.isNotEmpty)
          Section(
            header: '所在相册',
            children: [for (final album in d.albums) DetailRow(title: album.title)],
          ),
        const SizedBox(height: 32),
      ],
    );
  }
}

/// 详情的一行：左边标题，右边的值可以换行（镜头型号、文件名可能很长）
class DetailRow extends StatelessWidget {
  const DetailRow({super.key, required this.title, this.subtitle, this.value});

  final String title;
  final String? subtitle;
  final String? value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 11),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: TextStyle(fontSize: 17, color: context.label)),
              if (subtitle case final sub?) Text(sub, style: TextStyle(fontSize: 13, color: context.secondaryLabel)),
            ],
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              value ?? '',
              textAlign: TextAlign.right,
              style: TextStyle(fontSize: 17, color: context.secondaryLabel),
            ),
          ),
        ],
      ),
    );
  }
}
