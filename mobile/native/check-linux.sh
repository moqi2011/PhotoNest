#!/usr/bin/env bash
# PhotoNestKit 在 Linux 上的检查，在 Dockerfile 的 ios-test 镜像中运行（scripts/test.sh ios）。
set -euo pipefail

cd /app/mobile/native/PhotoNestKit

echo "==> 生成的接口代码与 docs/api/openapi.yaml 一致"
out=$(mktemp -d)
(cd /app/mobile/native/Tools && swift run -c release --skip-build swift-openapi-generator generate \
  /app/docs/api/openapi.yaml \
  --config /app/mobile/native/PhotoNestKit/Sources/PhotoNestAPI/openapi-generator-config.yaml \
  --output-directory "$out" >/dev/null 2>&1)
if ! diff -r -q "$out" Sources/PhotoNestAPI/Generated; then
  echo "PhotoNestAPI/Generated 与 docs/api/openapi.yaml 不一致，请运行 scripts/gen-ios-api.sh" >&2
  exit 1
fi

echo "==> 编译"
# 生成的代码对 Foundation/OpenAPIRuntime 一律写 public import，用不到时报警告；
# 只滤掉 Generated/ 下的这一种警告（连同它的代码上下文），其他警告与错误照常显示
swift build --build-tests 2>&1 | awk '
  /\/Generated\/[^:]+\.swift:[0-9]+:[0-9]+: warning: public import of .* was not used in public declarations/ { skip = 1; next }
  skip && /^ *([0-9]+ )?\|/ { next }
  { skip = 0; print }
'

echo "==> 单元测试"
swift test --skip-build
