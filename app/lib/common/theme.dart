import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

/// 与原 App 图标一致的蓝绿色
const brandColor = Color(0xFF1C8995);

ThemeData buildTheme(Brightness brightness) {
  final scheme = ColorScheme.fromSeed(seedColor: brandColor, brightness: brightness);
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    // iOS 上用系统字体与滑动返回
    platform: TargetPlatform.iOS,
    scaffoldBackgroundColor: brightness == Brightness.light ? const Color(0xFFF2F2F7) : Colors.black,
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: brightness == Brightness.light ? Colors.white : const Color(0xFF1C1C1E),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    appBarTheme: const AppBarTheme(centerTitle: false, scrolledUnderElevation: 0, backgroundColor: Colors.transparent),
  );
}

/// 原生错误（PlatformException）的提示文字：原生给的 message 已经是中文
String errorText(Object error) {
  if (error is PlatformException) {
    final message = error.message;
    return message == null || message.isEmpty ? '出错了（${error.code}）' : message;
  }
  return '$error';
}
