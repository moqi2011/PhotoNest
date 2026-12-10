#!/usr/bin/env bash
# 从 docs/api/openapi.yaml 生成 iOS 的接口代码（mobile/native/PhotoNestKit/Sources/PhotoNestAPI/Generated/）。
# 后端接口改动、运行 scripts/export-openapi.sh 之后运行。生成的代码要提交，不要手改。
#
#   scripts/gen-ios-api.sh           # 重新生成
#   scripts/gen-ios-api.sh --check   # 只检查是否一致（scripts/test.sh ios 与 CI 中运行）
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

out=mobile/native/PhotoNestKit/Sources/PhotoNestAPI/Generated
config=mobile/native/PhotoNestKit/Sources/PhotoNestAPI/openapi-generator-config.yaml
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 以当前用户运行，生成工具的构建缓存在 mobile/native/Tools/.build（已忽略）
mkdir "$tmp/out"
if ! docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp \
  -v "$PWD":/repo -v "$tmp/out":/out -w /repo/mobile/native/Tools swift:6.2-noble \
  swift run -c release --quiet swift-openapi-generator generate \
  /repo/docs/api/openapi.yaml --config "/repo/$config" --output-directory /out \
  >"$tmp/log" 2>&1; then
  cat "$tmp/log" >&2
  exit 1
fi
# 生成器的配置摘要之外的输出（警告等）
grep -v '^- \|^Swift OpenAPI Generator is running\|^Writing data to file' "$tmp/log" >&2 || true
gen=$tmp/out

if [ "${1:-}" = "--check" ]; then
  if ! diff -r -q "$gen" "$out" >/dev/null; then
    echo "$out 与 docs/api/openapi.yaml 不一致，请运行 scripts/gen-ios-api.sh" >&2
    diff -r -q "$gen" "$out" >&2 || true
    exit 1
  fi
  echo "iOS 接口代码与 OpenAPI 文档一致"
else
  rm -rf "$out"
  mkdir -p "$out"
  cp "$gen"/*.swift "$out"/
  echo "==> 已生成 $out（$(cat "$out"/*.swift | wc -l) 行）"
fi
