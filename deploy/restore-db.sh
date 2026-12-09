#!/usr/bin/env bash
# 在 N100 上从 NAS 的数据库备份恢复（文档 05 第 3.2 节）。
#
#   deploy/restore-db.sh --list                            # 列出可用的备份
#   deploy/restore-db.sh latest                            # 最近一次定时备份
#   deploy/restore-db.sh photonest-20261209-120000.dump    # 指定备份
#
# 步骤：停止应用（api、worker、beat、db-backup）→ 尽量先备份当前数据库 → 删除并重建数据库、导入备份
# → 启动全部服务（api 启动时执行迁移）。最近一次备份之后上传的照片由 iOS 的备份核对补回。

set -euo pipefail

cd "$(dirname "$0")"
COMPOSE=(docker compose -f docker-compose.yml)
APP_SERVICES=(api worker beat db-backup)

if [ "${1:-}" = "--list" ]; then
  "${COMPOSE[@]}" run --rm --no-deps --entrypoint sh db-backup -c 'ls -lht "$BACKUP_DIR"'
  exit 0
fi
if [ "$#" -ne 1 ]; then
  echo "用法：$0 <--list | latest | 备份文件名>" >&2
  exit 2
fi
target=$1

echo "将删除当前数据库，并从备份 ${target} 恢复。恢复期间服务不可用。"
read -r -p "确认请输入 yes：" answer
[ "$answer" = "yes" ] || { echo "已取消"; exit 1; }

echo "==> 停止应用"
"${COMPOSE[@]}" stop "${APP_SERVICES[@]}"

echo "==> 备份当前数据库（失败不影响恢复，例如数据库已经损坏或为空）"
"${COMPOSE[@]}" run --rm --entrypoint /scripts/backup.sh db-backup pre-restore \
  || echo "    当前数据库备份失败，继续恢复"

echo "==> 恢复"
"${COMPOSE[@]}" run --rm --entrypoint /scripts/restore.sh db-backup "$target" --yes

echo "==> 启动全部服务"
"${COMPOSE[@]}" up -d
echo "==> 完成。用 docker compose ps 确认各服务正常，再访问 /api/v1/server/ping"
