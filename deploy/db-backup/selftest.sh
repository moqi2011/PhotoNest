#!/bin/sh
# backup.sh / restore.sh 的自动测试，在 deploy/docker-compose.test.yml 的 backup-test 中运行
# （scripts/test.sh backup）：连接测试用的 PostgreSQL，NAS 用容器内的临时目录代替。

set -eu

NAS=$(mktemp -d)
export BACKUP_DIR="$NAS/backups/db" VOLUME_MARKER="$NAS/originals/.photonest-volume"
SCRIPTS=$(dirname "$0")
failures=0

pass() { echo "  ✓ $*"; }
fail() { echo "  ✗ $*"; failures=$((failures + 1)); }
rows() { psql -qtAX -c "SELECT string_agg(name, ',' ORDER BY id) FROM drill"; }
backups() { find "$BACKUP_DIR" -maxdepth 1 -name 'photonest-*.dump' 2>/dev/null | wc -l; }

psql -q -c "DROP TABLE IF EXISTS drill; CREATE TABLE drill (id int PRIMARY KEY, name text);
            INSERT INTO drill VALUES (1, 'a'), (2, 'b');"

echo "NAS 未挂载"
if "$SCRIPTS/backup.sh" once; then fail "应拒绝备份"; else pass "拒绝备份"; fi
[ "$(backups)" -eq 0 ] && pass "没有写入备份" || fail "不应写入备份"
if "$SCRIPTS/backup.sh" check; then fail "健康检查应失败"; else pass "健康检查失败"; fi

echo "备份"
mkdir -p "$NAS/originals" && echo test > "$VOLUME_MARKER"
"$SCRIPTS/backup.sh" once
[ "$(backups)" -eq 1 ] && pass "写入一份备份" || fail "应有一份备份，实际 $(backups)"
[ -z "$(find "$BACKUP_DIR" -name '.*.tmp')" ] && pass "没有残留临时文件" || fail "残留临时文件"
"$SCRIPTS/backup.sh" check && pass "健康检查通过" || fail "健康检查应通过"

echo "过期清理"
touch -d '31 days ago' "$BACKUP_DIR/photonest-20000101-000000.dump"
touch -d '29 days ago' "$BACKUP_DIR/photonest-20000102-000000.dump"
sleep 1 # 文件名精确到秒，避免与上一份重名
"$SCRIPTS/backup.sh" once
[ ! -e "$BACKUP_DIR/photonest-20000101-000000.dump" ] && pass "删除 30 天前的备份" || fail "未删除过期备份"
[ -e "$BACKUP_DIR/photonest-20000102-000000.dump" ] && pass "保留 30 天内的备份" || fail "误删未过期的备份"

echo "健康检查按最近一次备份的时间"
for f in "$BACKUP_DIR"/photonest-*.dump; do touch -d '8 hours ago' "$f"; done
if "$SCRIPTS/backup.sh" check; then fail "超过 7 小时应失败"; else pass "超过 7 小时失败"; fi
rm -f "$BACKUP_DIR/photonest-20000102-000000.dump"
for f in "$BACKUP_DIR"/photonest-*.dump; do touch "$f"; done

echo "恢复"
if "$SCRIPTS/restore.sh" latest; then fail "没有 --yes 应拒绝"; else pass "没有 --yes 时拒绝"; fi
if "$SCRIPTS/restore.sh" missing.dump --yes; then fail "文件不存在应失败"; else pass "文件不存在时失败"; fi
psql -q -c "INSERT INTO drill VALUES (3, 'after-backup'); UPDATE drill SET name = 'changed' WHERE id = 1;"
"$SCRIPTS/backup.sh" pre-restore
"$SCRIPTS/restore.sh" latest --yes
[ "$(rows)" = "a,b" ] && pass "恢复到备份时的数据" || fail "恢复后的数据为 $(rows)，应为 a,b"
[ -n "$(find "$BACKUP_DIR" -name 'pre-restore-*.dump')" ] && pass "保留恢复前的备份" || fail "没有恢复前的备份"

echo "从恢复前的备份再恢复"
"$SCRIPTS/restore.sh" "$(basename "$(ls -1t "$BACKUP_DIR"/pre-restore-*.dump | head -n 1)")" --yes
[ "$(rows)" = "changed,b,after-backup" ] && pass "恢复到恢复前的数据" || fail "数据为 $(rows)"

echo "损坏的备份"
echo broken > "$BACKUP_DIR/photonest-29991231-000000.dump"
if "$SCRIPTS/restore.sh" photonest-29991231-000000.dump --yes; then fail "应拒绝"; else pass "拒绝恢复"; fi
[ "$(rows)" = "changed,b,after-backup" ] && pass "现有数据库未被删除" || fail "现有数据库被改动：$(rows)"

rm -rf "$NAS"
if [ "$failures" -eq 0 ]; then
  echo "全部通过"
else
  echo "$failures 项失败"
  exit 1
fi
