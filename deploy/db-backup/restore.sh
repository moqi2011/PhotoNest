#!/bin/sh
# 从备份恢复数据库：删除现有数据库，重建后导入备份。
#
#   restore.sh <备份文件名或路径 | latest> --yes
#
# 在 db-backup 容器中运行，通常由 deploy/restore-db.sh 调用（它会先停掉应用并确认）。
# 整个导入在一个事务中完成，中途出错时数据库为空，不会是导入了一半的状态。

set -eu

BACKUP_DIR=${BACKUP_DIR:-/nas/backups/db}

if [ "$#" -ne 2 ] || [ "$2" != "--yes" ]; then
  echo "用法：$0 <备份文件 | latest> --yes" >&2
  exit 2
fi

case "$1" in
  latest) file=$(ls -1t "$BACKUP_DIR"/photonest-*.dump 2>/dev/null | head -n 1) ;;
  /*) file=$1 ;;
  *) file="$BACKUP_DIR/$1" ;;
esac
if [ -z "$file" ] || [ ! -f "$file" ]; then
  echo "错误：找不到备份文件 ${file:-（$BACKUP_DIR 下没有备份）}" >&2
  exit 1
fi

# 先确认备份可读，再删除现有数据库
pg_restore --list "$file" >/dev/null

db=${PGDATABASE:?}
echo "==> 从 $file 恢复数据库 $db"
dropdb --maintenance-db=postgres --force --if-exists "$db"
createdb --maintenance-db=postgres "$db"
pg_restore --dbname="$db" --no-owner --single-transaction --exit-on-error "$file"
echo "==> 恢复完成"
