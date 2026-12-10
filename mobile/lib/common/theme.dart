import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

/// 与 App 图标一致的蓝绿色，作为 iOS 的强调色（按钮、链接、选中标记）
const brandColor = CupertinoDynamicColor.withBrightness(color: Color(0xFF1C8995), darkColor: Color(0xFF3FB6C2));

/// iOS 原生风格：系统字体与动态颜色，深色模式跟随系统
const appTheme = CupertinoThemeData(
  primaryColor: brandColor,
  scaffoldBackgroundColor: CupertinoColors.systemGroupedBackground,
);

/// 常用的系统颜色（按当前明暗模式取值）
extension SystemColors on BuildContext {
  Color resolve(Color color) => CupertinoDynamicColor.resolve(color, this);
  Color get label => resolve(CupertinoColors.label);
  Color get secondaryLabel => resolve(CupertinoColors.secondaryLabel);
  Color get tertiaryLabel => resolve(CupertinoColors.tertiaryLabel);
  Color get groupedCard => resolve(CupertinoColors.secondarySystemGroupedBackground);
  Color get tint => resolve(brandColor);
  Color get destructive => resolve(CupertinoColors.systemRed);
  TextStyle get bodyStyle => CupertinoTheme.of(this).textTheme.textStyle;
}

/// 原生错误（PlatformException）的提示文字：原生给的 message 已经是中文
String errorText(Object error) {
  if (error is PlatformException) {
    final message = error.message;
    return message == null || message.isEmpty ? '出错了（${error.code}）' : message;
  }
  return '$error';
}
