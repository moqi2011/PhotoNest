#!/usr/bin/env bash
# 把当前工作区（含未提交的修改）同步到测试主机，在 Docker 中跑测试。
#
#   scripts/remote-test.sh                    # 后端（ruff + mypy + pytest）和 Web 前端的全部检查
#   scripts/remote-test.sh pytest -k upload   # 后端：只跑指定命令
#   scripts/remote-test.sh web                # Web 前端：npm run check
#   scripts/remote-test.sh web npm test       # Web 前端：只跑指定命令
#
# 环境变量：
#   PHOTONEST_TEST_HOST  SSH 主机（默认 photonest-test，见 ~/.ssh/config）
#   PHOTONEST_TEST_DIR   测试主机上的代码目录（默认 /root/photonest）

set -euo pipefail

HOST="${PHOTONEST_TEST_HOST:-photonest-test}"
DIR="${PHOTONEST_TEST_DIR:-/root/photonest}"
COMPOSE="docker compose -f deploy/docker-compose.test.yml"

cd "$(git rev-parse --show-toplevel)"

echo "==> 同步代码到 ${HOST}:${DIR}"
# 已跟踪文件 + 未被忽略的新文件；本地已删除的文件 tar 会跳过。
# 每次解压到新目录再替换，远程不会残留本地已删除的文件。
git ls-files -z --cached --others --exclude-standard \
  | tar --null --files-from=- --ignore-failed-read -czf - 2>/dev/null \
  | ssh "$HOST" "set -e; rm -rf '${DIR}.new'; mkdir -p '${DIR}.new'; tar xzf - -C '${DIR}.new'; rm -rf '${DIR}'; mv '${DIR}.new' '${DIR}'"

# 在终端中运行时分配伪终端，保留彩色输出；被其他程序调用时不分配
tty_flag=-T
[ -t 1 ] && tty_flag=-t

# run_service <服务> [命令...]：在测试主机上构建镜像并运行
run_service() {
  local service=$1
  shift
  local quoted_args=""
  if [ "$#" -gt 0 ]; then
    quoted_args=$(printf ' %q' "$@")
  fi
  echo "==> 构建镜像并运行 ${service}"
  ssh "$tty_flag" "$HOST" "cd '${DIR}' && ${COMPOSE} run --rm --build ${service}${quoted_args}"
}

status=0
if [ "$#" -eq 0 ]; then
  run_service test || status=$?
  run_service web-test || status=$?
elif [ "$1" = "web" ]; then
  shift
  run_service web-test "$@" || status=$?
else
  run_service test "$@" || status=$?
fi
ssh "$HOST" "cd '${DIR}' && ${COMPOSE} down --remove-orphans >/dev/null 2>&1" || true

if [ "$status" -eq 0 ]; then
  echo "==> 通过"
else
  echo "==> 失败（退出码 ${status}）"
fi
exit "$status"
