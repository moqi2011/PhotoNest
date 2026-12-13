#!/bin/sh
set -eu

case "${1:-}" in
  api)
    # 迁移在 api 容器启动时执行（文档 05 第 4 节）；升级前的 pg_dump 在 M4 加入
    python manage.py migrate --noinput
    python manage.py collectstatic --noinput
    # ASGI 下用连接池（见 settings/base.py）
    DJANGO_DB_POOL=1 exec gunicorn photonest.asgi:application \
      --worker-class uvicorn_worker.UvicornWorker \
      --workers "${API_WORKERS:-3}" \
      --bind 0.0.0.0:8000 \
      --timeout 300 \
      --access-logfile -
    ;;
  worker)
    exec celery -A photonest worker -Q default,media -c "${WORKER_CONCURRENCY:-3}" -l info
    ;;
  beat)
    exec celery -A photonest beat -l info -s /tmp/celerybeat-schedule
    ;;
  *)
    exec "$@"
    ;;
esac
