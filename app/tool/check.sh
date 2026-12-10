#!/bin/sh
# App 界面（Flutter）的检查，在 Docker 中运行（scripts/test.sh app）：
# 生成的原生接口代码与 pigeons/native.dart 一致、格式、静态检查、测试。
set -eu
cd "$(dirname "$0")/.."

echo "==> Pigeon 生成的代码与 pigeons/native.dart 一致"
saved=$(mktemp -d)
cp lib/native/native.g.dart ios/Runner/Native/Native.g.swift "$saved/"
dart run pigeon --input pigeons/native.dart >/dev/null
dart format lib/native >/dev/null
if ! diff -q "$saved/native.g.dart" lib/native/native.g.dart >/dev/null \
  || ! diff -q "$saved/Native.g.swift" ios/Runner/Native/Native.g.swift >/dev/null; then
  echo "生成的代码已过期：运行 scripts/gen-app-native.sh 后提交" >&2
  exit 1
fi

echo "==> 格式"
dart format --output=none --set-exit-if-changed lib test pigeons

echo "==> 静态检查"
flutter analyze

echo "==> 测试"
flutter test
