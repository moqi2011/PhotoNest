#!/usr/bin/env bash
# 在开发机上看 App 界面：Docker 中编译 Linux 桌面版（Debug），在宿主机上运行（文档 07 第 8 节）。
# 原生接口是假实现：登录真的连服务器（例如 scripts/lan-server.sh 起的开发服务器），备份进度是模拟的。
#
#   scripts/app-linux.sh          编译并运行
#   scripts/app-linux.sh build    只编译
#
# 要热重载就在宿主机安装 Flutter SDK 与 GTK 开发库，在 mobile/ 中 flutter run -d linux（见 mobile/README.md）。
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

docker build -q -f deploy/Dockerfile --target app-linux -t photonest-app-linux . >/dev/null
docker volume create photonest-pub >/dev/null
docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -e PUB_CACHE=/pub -v photonest-pub:/pub \
  -v "$PWD/mobile:/app" -w /app photonest-app-linux \
  sh -c 'flutter pub get >/dev/null && flutter build linux --debug'

bundle=mobile/build/linux/x64/debug/bundle
echo "==> 已编译：$bundle/photonest"
[ "${1:-}" = "build" ] && exit 0
exec "$bundle/photonest"
