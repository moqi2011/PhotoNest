#!/usr/bin/env bash
# 在测试主机上生成 OpenAPI 文档，写回本地的 docs/api/openapi.yaml。
# 接口有改动时运行，然后检查 git diff，确认变化符合预期。
set -euo pipefail
cd "$(dirname "$0")/.."

out=$(mktemp)
trap 'rm -f "$out"' EXIT
# 生成结果放在两个标记行之间，和构建、容器的输出分开
scripts/remote-test.sh sh -c \
  'echo "--- openapi begin ---"; python manage.py spectacular --validate --fail-on-warn 2>/dev/null; echo "--- openapi end ---"' \
  > "$out"
sed -n '/^--- openapi begin ---$/,/^--- openapi end ---$/p' "$out" | sed '1d;$d' > docs/api/openapi.yaml
if [ ! -s docs/api/openapi.yaml ]; then
  echo "生成失败，输出见：" >&2
  cat "$out" >&2
  exit 1
fi
echo "==> 已写入 docs/api/openapi.yaml（$(wc -l < docs/api/openapi.yaml) 行）"
