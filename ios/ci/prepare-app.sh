#!/usr/bin/env bash
# 准备 app/ios 工程（CI 编译、归档前调用）：Flutter 依赖、Generated.xcconfig、插件的 Swift Package。
#   ios/ci/prepare-app.sh simulator          模拟器、Debug（CI 编译检查）
#   ios/ci/prepare-app.sh release <构建号>    真机、Release（归档上传 TestFlight）
set -euo pipefail
cd "$(dirname "$0")/../../app"
flutter pub get
# 只生成 Xcode 需要的配置，不编译；Dart 代码由 Xcode 的构建阶段（xcode_backend.sh）按这里的模式编译，
# 所以模式要与 xcodebuild 的 -configuration 一致
case "${1:-}" in
  simulator) flutter build ios --simulator --debug --config-only ;;
  release) flutter build ios --release --no-codesign --config-only --build-number="${2:?缺少构建号}" ;;
  *) echo "用法：$0 simulator | release <构建号>" >&2; exit 2 ;;
esac
# 用 PhotoNestKit 锁定的依赖版本（与 Linux 上的测试一致），否则 Xcode 会重新解析到最新版本
resolved=ios/Runner.xcworkspace/xcshareddata/swiftpm
mkdir -p "$resolved"
cp ../ios/PhotoNestKit/Package.resolved "$resolved/"
