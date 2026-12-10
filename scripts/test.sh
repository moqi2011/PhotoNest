#!/usr/bin/env bash
# 在本机 Docker 中跑测试：与生产相同的系统依赖（ExifTool、libvips、FFmpeg），数据库用 PostgreSQL。
#
#   scripts/test.sh                    # 后端（ruff + mypy + pytest）、数据库备份脚本、Web 前端、iOS 业务代码和 App 界面的全部检查
#   scripts/test.sh pytest -k upload   # 后端：只跑指定命令
#   scripts/test.sh web                # Web 前端：npm run check
#   scripts/test.sh web npm test       # Web 前端：只跑指定命令
#   scripts/test.sh backup             # 数据库备份与恢复脚本（deploy/db-backup）
#   scripts/test.sh ios                # iOS 业务代码（mobile/native/PhotoNestKit）：接口代码一致、编译、单元测试
#   scripts/test.sh ios swift test --filter 分片   # iOS：只跑指定命令
#   scripts/test.sh app                # App 界面（mobile/，Flutter）：生成代码一致、格式、静态检查、测试
#   scripts/test.sh app flutter test test/format_test.dart
#   scripts/test.sh e2e                # 端到端测试（Playwright），结果与截图在 web/e2e-results
#   scripts/test.sh e2e npx playwright test -g 时间线
#
# 镜像从当前工作区构建（含未提交的修改），排除的文件见 .dockerignore。

set -euo pipefail

COMPOSE=(docker compose -f deploy/docker-compose.test.yml)
COMPOSE_E2E=(docker compose -f deploy/docker-compose.e2e.yml)

cd "$(git rev-parse --show-toplevel)"

# 在终端中运行时分配伪终端，保留彩色输出；被其他程序调用时不分配
tty_flag=-T
[ -t 1 ] && tty_flag=

# run_service <compose 文件> <服务> [命令...]：构建镜像并运行
run_service() {
  local file=$1 service=$2
  shift 2
  echo "==> 构建镜像并运行 ${service}"
  docker compose -f "$file" run --rm --build $tty_flag "$service" "$@"
}

# 端到端测试：整套环境（Nginx、Django、PostgreSQL、Redis）每次从空数据开始
run_e2e() {
  local status=0
  "${COMPOSE_E2E[@]}" down -v --remove-orphans >/dev/null 2>&1 || true
  # 目录由当前用户创建；e2e 容器以 root 运行，结束后再把写入的文件改回当前用户
  rm -rf web/e2e-results 2>/dev/null || true
  mkdir -p web/e2e-results
  run_service deploy/docker-compose.e2e.yml e2e "$@" || status=$?
  if [ "$status" -ne 0 ]; then
    echo "==> 服务日志：错误与非 2xx 响应（最后 60 行）"
    "${COMPOSE_E2E[@]}" logs --no-color api nginx 2>&1 \
      | grep -E '" [45][0-9][0-9] | [45][0-9][0-9]$|rror|Traceback|WORKER|Killed|emerg|crit' | tail -60 || true
    "${COMPOSE_E2E[@]}" ps -a --format '{{.Service}} {{.Status}}' || true
  fi
  "${COMPOSE_E2E[@]}" run --rm --no-deps -T --entrypoint chown e2e -R "$(id -u):$(id -g)" /app/web/e2e-results || true
  "${COMPOSE_E2E[@]}" down -v --remove-orphans >/dev/null 2>&1 || true
  echo "==> 测试结果与截图在 web/e2e-results"
  return "$status"
}

status=0
if [ "$#" -eq 0 ]; then
  run_service deploy/docker-compose.test.yml test || status=$?
  run_service deploy/docker-compose.test.yml backup-test || status=$?
  run_service deploy/docker-compose.test.yml web-test || status=$?
  run_service deploy/docker-compose.test.yml ios-test || status=$?
  run_service deploy/docker-compose.test.yml app-test || status=$?
elif [ "$1" = "ios" ]; then
  shift
  run_service deploy/docker-compose.test.yml ios-test "$@" || status=$?
elif [ "$1" = "app" ]; then
  shift
  run_service deploy/docker-compose.test.yml app-test "$@" || status=$?
elif [ "$1" = "backup" ]; then
  run_service deploy/docker-compose.test.yml backup-test || status=$?
elif [ "$1" = "web" ]; then
  shift
  run_service deploy/docker-compose.test.yml web-test "$@" || status=$?
elif [ "$1" = "e2e" ]; then
  shift
  run_e2e "$@" || status=$?
else
  run_service deploy/docker-compose.test.yml test "$@" || status=$?
fi
"${COMPOSE[@]}" down --remove-orphans >/dev/null 2>&1 || true

if [ "$status" -eq 0 ]; then
  echo "==> 通过"
else
  echo "==> 失败（退出码 ${status}）"
fi
exit "$status"
