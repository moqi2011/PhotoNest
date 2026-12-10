#!/usr/bin/env bash
# 归档 App（app/ios，Flutter 工程）并上传到 TestFlight（.github/workflows/ios.yml 的 testflight 任务调用）。
#
# 需要的环境变量（来自 GitHub Secrets，见 ios/README.md）：
#   APPLE_TEAM_ID              开发者团队 ID
#   ASC_KEY_ID                 App Store Connect API Key 的 Key ID
#   ASC_ISSUER_ID              Issuer ID
#   ASC_PRIVATE_KEY            .p8 文件的内容
#   BUILD_NUMBER               构建号（每次上传必须递增）
#
# 签名：归档时不签名，导出时由 xcodebuild 用 API Key 申请 Xcode 云端托管的分发证书签名，
# 证书由苹果保管，不需要在仓库或 CI 中保存证书和私钥。API Key 需要 Admin 角色。
set -euo pipefail
ci="$(cd "$(dirname "$0")" && pwd)"

for name in APPLE_TEAM_ID ASC_KEY_ID ASC_ISSUER_ID ASC_PRIVATE_KEY BUILD_NUMBER; do
  [ -n "${!name:-}" ] || { echo "缺少环境变量 $name" >&2; exit 1; }
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
key="$work/AuthKey_$ASC_KEY_ID.p8"
printf '%s\n' "$ASC_PRIVATE_KEY" > "$key"
chmod 600 "$key"
auth=(
  -allowProvisioningUpdates
  -authenticationKeyPath "$key"
  -authenticationKeyID "$ASC_KEY_ID"
  -authenticationKeyIssuerID "$ASC_ISSUER_ID"
)

echo "==> 准备工程（构建号 $BUILD_NUMBER）"
"$ci/prepare-app.sh" release "$BUILD_NUMBER"
cd "$ci/../../app/ios"

echo "==> 归档"
xcodebuild archive \
  -workspace Runner.xcworkspace \
  -scheme Runner \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$work/PhotoNest.xcarchive" \
  DEVELOPMENT_TEAM="$APPLE_TEAM_ID" \
  CODE_SIGNING_ALLOWED=NO \
  | xcbeautify --renderer github-actions

echo "==> 签名并上传到 App Store Connect"
sed "s/TEAM_ID/$APPLE_TEAM_ID/" "$ci/ExportOptions.plist" > "$work/ExportOptions.plist"
xcodebuild -exportArchive \
  -archivePath "$work/PhotoNest.xcarchive" \
  -exportOptionsPlist "$work/ExportOptions.plist" \
  -exportPath "$work/export" \
  "${auth[@]}" \
  | xcbeautify --renderer github-actions

echo "==> 已上传构建 $BUILD_NUMBER，App Store Connect 处理完成后（通常 10~30 分钟）出现在 TestFlight"
