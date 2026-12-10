import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'native/bridge.dart';
import 'native/fake.dart';
import 'state.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // iOS 上用原生实现；在 Linux 桌面上调界面时用假实现（文档 07 第 8 节）
  final native = Platform.isIOS ? NativeBridge.platform() : fakeNative();
  runApp(ProviderScope(overrides: [nativeProvider.overrideWithValue(native)], child: const PhotoNestApp()));
}
