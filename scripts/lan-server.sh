#!/usr/bin/env bash
# 在这台电脑上运行局域网开发服务器，供 iPhone 上调试 App（deploy/docker-compose.lan.yml）。
#
#   scripts/lan-server.sh up       # 构建并启动，打印手机上要填的服务器地址与账号
#   scripts/lan-server.sh status   # 各服务状态
#   scripts/lan-server.sh logs     # 跟踪 api、worker、nginx 的日志
#   scripts/lan-server.sh down     # 停止（数据保留）
#   scripts/lan-server.sh reset    # 停止并删除全部数据
#
# 环境变量：LAN_IP（默认取默认路由所在网卡的地址）、LAN_HTTP_PORT（默认 8080）、LAN_HTTPS_PORT（默认 8443）、
#           LAN_USERNAME / LAN_PASSWORD（App 登录账号，默认 ios / photonest-dev）
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

if [ -z "${LAN_IP:-}" ]; then
  LAN_IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "src") print $(i + 1)}')
fi
export LAN_IP LAN_HTTP_PORT=${LAN_HTTP_PORT:-8080} LAN_HTTPS_PORT=${LAN_HTTPS_PORT:-8443}
export LAN_USERNAME=${LAN_USERNAME:-ios} LAN_PASSWORD=${LAN_PASSWORD:-photonest-dev}
[ -n "$LAN_IP" ] || { echo "找不到局域网地址，请用 LAN_IP=... 指定" >&2; exit 1; }
COMPOSE=(docker compose -f deploy/docker-compose.lan.yml)
url="http://$LAN_IP:$LAN_HTTP_PORT"

case "${1:-up}" in
  up)
    "${COMPOSE[@]}" up -d --build --wait api worker nginx
    # 从局域网地址自检：与手机访问的路径相同（经 Nginx）
    if curl -fsS --max-time 5 "$url/api/v1/server/ping" >/dev/null; then
      echo
      echo "==> 局域网开发服务器已启动"
      echo "    App 的服务器地址：$url"
      echo "    浏览器看 Web 端：https://$LAN_IP:$LAN_HTTPS_PORT（自签证书，提示不安全时选继续访问）"
      echo "    账号：$LAN_USERNAME   密码：$LAN_PASSWORD"
      echo "    手机与这台电脑需在同一局域网；连不上时检查这台电脑的防火墙是否放行 TCP $LAN_HTTP_PORT、$LAN_HTTPS_PORT。"
    else
      echo "已启动，但从 $url 访问不到 /api/v1/server/ping，用 scripts/lan-server.sh logs 查看" >&2
      exit 1
    fi
    ;;
  status) "${COMPOSE[@]}" ps ;;
  logs) "${COMPOSE[@]}" logs -f --tail 50 api worker nginx ;;
  down) "${COMPOSE[@]}" down ;;
  reset) "${COMPOSE[@]}" down -v ;;
  *) echo "用法：$0 [up|status|logs|down|reset]" >&2; exit 2 ;;
esac
