#!/usr/bin/env bash
# 用官方 thumbhash JS 包生成 ThumbHash 测试向量，写到 tests/data/thumbhash_vectors.json。
# 升级 web/package.json 中的 thumbhash 后运行，tests/test_thumbhash.py 会检查版本是否一致。
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

out=tests/data/thumbhash_vectors.json
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT

docker compose -f deploy/docker-compose.test.yml build web-test >&2
docker compose -f deploy/docker-compose.test.yml run --rm -T web-test \
  node scripts/gen-thumbhash-vectors.mjs > "$tmp"
mkdir -p "$(dirname "$out")"
chmod 644 "$tmp"
mv "$tmp" "$out"
trap - EXIT
echo "==> 已写入 $out（$(grep -c '"name"' "$out") 个用例）"
