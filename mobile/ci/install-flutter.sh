#!/usr/bin/env bash
# 在 GitHub 的 macOS 机器上安装 Flutter（.github/workflows/ios.yml 调用）。
# 版本与 deploy/Dockerfile 的 FLUTTER_VERSION、mobile/README.md 一致，三处一起升级。
set -euo pipefail
version=3.50.2
sha256=b68ccf5b6632f71ab0c8c7071e9e5017880933a311c164a51c7d03719f7d9578  # flutter_macos_arm64_${version}-stable.zip
dir="${RUNNER_TEMP:-/tmp}/flutter-sdk"
zip="$dir.zip"
curl -fsSL -o "$zip" "https://storage.googleapis.com/flutter_infra_release/releases/stable/macos/flutter_macos_arm64_${version}-stable.zip"
echo "$sha256  $zip" | shasum -a 256 -c -
mkdir -p "$dir"
unzip -q "$zip" -d "$dir"
rm "$zip"
flutter="$dir/flutter/bin"
"$flutter/flutter" config --no-analytics --no-cli-animations >/dev/null
"$flutter/flutter" --version
[ -n "${GITHUB_PATH:-}" ] && echo "$flutter" >> "$GITHUB_PATH"
