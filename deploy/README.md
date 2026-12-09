# 在 N100 上部署

对应文档 05 第 1、2 节。以下命令在 N100 上执行。

## 1. NFS 挂载（NAS → N100）

NAS 端导出 `/volume1/photonest`（下有 `originals/`、`backups/`），只允许 N100 的 IP，NFSv4.1、`sync`，用户映射到 uid 1000。

N100 端：

```bash
sudo mkdir -p /mnt/photonest
echo 'nas.lan:/volume1/photonest  /mnt/photonest  nfs4  vers=4.1,hard,proto=tcp,noatime,_netdev,rsize=1048576,wsize=1048576  0  0' | sudo tee -a /etc/fstab
sudo mount /mnt/photonest

# Docker 在 NFS 挂载之后才启动
sudo systemctl edit docker   # 加入：
#   [Unit]
#   After=remote-fs.target
#   Requires=remote-fs.target
```

**卷标记文件**：只在确认 NFS 已挂载后执行一次。应用写入原文件前会检查这个文件，防止 NFS 未挂载时把照片写到 N100 本地的空目录里。

```bash
mountpoint /mnt/photonest   # 必须输出 "is a mountpoint"
mkdir -p /mnt/photonest/originals/.tmp
uuidgen | tee /mnt/photonest/originals/.photonest-volume
# 把输出的值填入 .env 的 PHOTONEST_ORIGINALS_VOLUME_ID
```

## 2. Docker 配置

`/etc/docker/daemon.json`：

```json
{
  "userland-proxy": false,
  "ipv6": true,
  "ip6tables": true,
  "log-driver": "json-file",
  "log-opts": { "max-size": "20m", "max-file": "5" }
}
```

**`userland-proxy: false` 是安全要求**：开启用户态代理时，从公网 IPv6 进来的请求在容器里看到的来源地址是 Docker 网关，Nginx 无法区分内外网，也无法按真实 IP 限流。关闭后用 iptables/ip6tables 转发，保留真实来源地址。

## 3. 核显验证

```bash
ls -l /dev/dri                 # 应有 renderD128
getent group render            # 记下 GID，填入 .env 的 RENDER_GID
```

服务启动后在容器内验证：

```bash
docker compose exec worker vainfo
# 输出中应包含 VAProfileHEVCMain10 / VAEntrypointVLD 与 VAProfileH264Main / VAEntrypointEncSlice
```

## 4. HTTPS 证书

家宽 80 端口被封，用 acme.sh 的 DNS 验证签发（以阿里云 DNS 为例，其他服务商见 acme.sh 文档）：

```bash
curl https://get.acme.sh | sh -s email=<你的邮箱>
export Ali_Key=... Ali_Secret=...
~/.acme.sh/acme.sh --issue --dns dns_ali -d photos.example.com
~/.acme.sh/acme.sh --install-cert -d photos.example.com \
  --fullchain-file /srv/photonest/certs/fullchain.pem \
  --key-file /srv/photonest/certs/privkey.pem \
  --reloadcmd "docker compose -f $(pwd)/docker-compose.yml exec nginx nginx -s reload"
```

## 5. 启动

```bash
sudo mkdir -p /srv/photonest/{derived,uploads,postgres,redis,ddns-go,certs}
sudo chown 1000:1000 /srv/photonest/{derived,uploads}

cp .env.example .env    # 填写全部空值
docker compose up -d --build
docker compose exec api python manage.py createsuperuser
```

然后在 `http://<LAN_IP>:9876` 配置 ddns-go，在路由器上把 `HTTPS_PORT`（默认 8443）转发到 N100。

## 6. 数据库备份与恢复

`db-backup` 服务每 6 小时把数据库 `pg_dump` 到 NAS 的 `backups/db/`，保留 30 天（文档 05 第 3.1 节）。NFS 未挂载时拒绝备份，5 分钟后重试；7 小时内没有成功的备份时，`docker compose ps` 中显示为 `unhealthy`。

```bash
docker compose logs db-backup                                          # 备份记录
docker compose run --rm --entrypoint /scripts/backup.sh db-backup once # 立即备份（升级前执行）
./restore-db.sh --list                                                 # 列出备份
./restore-db.sh latest                                                 # 从最近一次备份恢复（需输入 yes 确认）
```

恢复会停止应用、先把当前数据库另存为 `pre-restore-*.dump`、删除并重建数据库后导入备份，再启动全部服务。最近一次备份之后上传的照片，原文件仍在 NAS 上，由 iOS 的备份核对补回（文档 05 第 3.2 节）。

**恢复演练**（每个版本发布前）：记下各用户的照片数 → `./restore-db.sh latest` → 确认能登录、照片数与备份时一致、缩略图正常显示。

## 7. M0 验收

- [ ] `https://photos.example.com:8443/api/v1/server/ping` 返回 `"status": "ok"`，`checks` 全部为 `true`
- [ ] 从内网可以打开 `https://photos.example.com:8443/admin/` 并登录；从外网（手机关 Wi-Fi）访问返回 404
- [ ] `umount /mnt/photonest` 后，ping 的 `checks.originals` 变为 `false`
- [ ] 容器内 `vainfo` 输出正常
- [ ] `db-backup` 为 `healthy`，NAS 的 `backups/db/` 下有备份文件；`umount` 后日志提示拒绝备份
