#!/bin/sh
# 端到端测试用：Nginx 启动时生成自签证书（生产用 acme.sh 申请的证书，见 deploy/README.md）。
# 放在 /docker-entrypoint.d/ 中，在渲染配置模板（20-envsubst-on-templates.sh）之前运行。
set -eu
dir=/etc/nginx/certs
mkdir -p "$dir"
if [ ! -f "$dir/fullchain.pem" ]; then
  openssl req -x509 -newkey rsa:2048 -nodes -days 2 \
    -subj "/CN=${SERVER_NAME}" -addext "subjectAltName=DNS:${SERVER_NAME}" \
    -keyout "$dir/privkey.pem" -out "$dir/fullchain.pem" 2>/dev/null
fi
