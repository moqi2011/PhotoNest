#!/bin/sh
# 数据库定时备份（文档 05 第 3.1 节）：pg_dump 写到 NAS 的 backups/db/，每 6 小时一次，保留 30 天。
#
# 在 db-backup 容器中运行（与数据库同一版本的 PostgreSQL 镜像，pg_dump 与服务器版本一致）：
#
#   backup.sh          # 常驻：每 5 分钟检查一次，最近一次备份超过间隔就备份，失败 5 分钟后重试
#   backup.sh once     # 立即备份一次（升级前手动执行）
#   backup.sh check    # 健康检查：最近一次备份在间隔 + 1 小时内
#   backup.sh pre-restore  # 恢复前备份当前数据库（前缀 pre-restore，不算作定时备份，同样 30 天后清理）
#
# 连接参数用 libpq 的环境变量（PGHOST、PGUSER、PGPASSWORD、PGDATABASE）。

set -eu

BACKUP_DIR=${BACKUP_DIR:-/nas/backups/db}
# NAS 卷标记：NFS 未挂载时挂载点是 N100 本地的空目录，备份写进去等于没有备份
VOLUME_MARKER=${VOLUME_MARKER:-/nas/originals/.photonest-volume}
INTERVAL_HOURS=${BACKUP_INTERVAL_HOURS:-6}
KEEP_DAYS=${BACKUP_KEEP_DAYS:-30}
RETRY_SECONDS=300

log() {
  echo "$(date '+%F %T') $*"
}

# 最近一次定时备份的文件（不含恢复前的安全备份）
latest_backup() {
  ls -1t "$BACKUP_DIR"/photonest-*.dump 2>/dev/null | head -n 1
}

# 距最近一次备份的秒数；没有备份时返回一个很大的数
backup_age() {
  latest=$(latest_backup)
  if [ -z "$latest" ]; then
    echo 999999999
  else
    echo $(($(date +%s) - $(stat -c %Y "$latest")))
  fi
}

# backup_once [文件名前缀]
backup_once() {
  prefix=${1:-photonest}
  if [ ! -f "$VOLUME_MARKER" ]; then
    log "错误：找不到 NAS 卷标记 $VOLUME_MARKER，NFS 可能未挂载，不备份"
    return 1
  fi
  mkdir -p "$BACKUP_DIR"
  name="$prefix-$(date +%Y%m%d-%H%M%S).dump"
  tmp="$BACKUP_DIR/.$name.tmp"
  # 先写临时文件，确认能读出目录后再改名：中途失败不会留下看起来正常的残缺备份
  if ! pg_dump --format=custom --file="$tmp"; then
    rm -f "$tmp"
    log "错误：pg_dump 失败"
    return 1
  fi
  if ! pg_restore --list "$tmp" >/dev/null; then
    rm -f "$tmp"
    log "错误：备份文件无法读取"
    return 1
  fi
  sync "$tmp"
  mv "$tmp" "$BACKUP_DIR/$name"
  sync "$BACKUP_DIR"
  log "已备份 $BACKUP_DIR/$name（$(du -h "$BACKUP_DIR/$name" | cut -f1)）"

  # 只在备份成功后清理，刚写入的这份不会被删
  find "$BACKUP_DIR" -maxdepth 1 -name '*.dump' -mmin +$((KEEP_DAYS * 24 * 60)) -print -delete \
    | sed 's/^/已删除过期备份 /'
  find "$BACKUP_DIR" -maxdepth 1 -name '.*.tmp' -mmin +1440 -delete
}

case "${1:-loop}" in
  once)
    backup_once
    ;;
  pre-restore)
    backup_once pre-restore
    ;;
  check)
    [ "$(backup_age)" -lt $(((INTERVAL_HOURS + 1) * 3600)) ]
    ;;
  loop)
    log "数据库备份：每 ${INTERVAL_HOURS} 小时一次，保留 ${KEEP_DAYS} 天，写到 $BACKUP_DIR"
    while true; do
      if [ "$(backup_age)" -ge $((INTERVAL_HOURS * 3600)) ]; then
        backup_once || log "将在 $((RETRY_SECONDS / 60)) 分钟后重试"
      fi
      sleep "$RETRY_SECONDS"
    done
    ;;
  *)
    echo "用法：$0 [loop|once|check|pre-restore]" >&2
    exit 2
    ;;
esac
