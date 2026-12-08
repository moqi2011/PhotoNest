# PhotoNest 服务端镜像：api / worker / beat 共用
#
# 构建（在仓库根目录）：docker compose -f deploy/docker-compose.yml build
# 阶段：base（系统依赖）→ test（开发依赖，供 scripts/remote-test.sh 使用）
#                       → runtime（生产镜像，最后一个阶段，默认构建目标）

FROM ghcr.io/astral-sh/uv:0.13 AS uv

FROM python:3.12-slim-trixie AS base

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PYTHON_DOWNLOADS=never \
    UV_PROJECT_ENVIRONMENT=/opt/venv \
    PATH=/opt/venv/bin:$PATH

# Debian 13 (trixie)：libvips 8.16、FFmpeg 7.1、ExifTool 13。
# - libheif-plugin-libde265：HEIC（HEVC）解码插件，必须显式安装，否则读不了 iPhone 照片。
#   不用 pip 的 pyvips-binary：它附带的 libheif 没有 HEVC 解码器。
# - intel-media-va-driver-non-free 在 non-free 源中，N100 核显（Alder Lake-N）需要它。
#   能否用 QSV 是 M0 的验证项之一，不行的话改用 jellyfin-ffmpeg。
RUN sed -i 's/^Components: main$/Components: main non-free non-free-firmware/' \
        /etc/apt/sources.list.d/debian.sources \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
        libpq5 \
        libvips42t64 \
        libheif-plugin-libde265 \
        libimage-exiftool-perl \
        ffmpeg \
        intel-media-va-driver-non-free \
        vainfo \
    && rm -rf /var/lib/apt/lists/*

# uid 1000 需与 NAS 上 NFS 的用户映射一致（文档 05 第 1.2 节）
RUN groupadd --gid 1000 photonest \
    && useradd --uid 1000 --gid 1000 --create-home photonest

COPY --from=uv /uv /usr/local/bin/uv
WORKDIR /app

# ---------------------------------------------------------------------------

FROM base AS test

# 测试用 libvips 的 heifsave 生成 HEIC 样张，需要 HEVC 编码插件（生产镜像不需要）
RUN apt-get update \
    && apt-get install -y --no-install-recommends libheif-plugin-x265 \
    && rm -rf /var/lib/apt/lists/*

# 以非 root 用户运行，/app 本身不可写，各工具的缓存放到 /tmp
ENV DJANGO_SETTINGS_MODULE=photonest.settings.test \
    RUFF_CACHE_DIR=/tmp/ruff-cache \
    MYPY_CACHE_DIR=/tmp/mypy-cache
COPY pyproject.toml uv.lock ./
RUN uv sync --locked --no-install-project
COPY --chown=photonest:photonest . .
USER photonest
CMD ["sh", "-c", "ruff check . && ruff format --check . && mypy . && pytest -p no:cacheprovider"]

# ---------------------------------------------------------------------------

FROM base AS runtime

ENV DJANGO_SETTINGS_MODULE=photonest.settings.prod
COPY pyproject.toml uv.lock ./
RUN uv sync --locked --no-dev --no-install-project

COPY --chown=photonest:photonest . .
RUN chmod +x deploy/docker-entrypoint.sh \
    && mkdir -p /app/staticfiles && chown photonest:photonest /app/staticfiles

USER photonest
ENV DJANGO_STATIC_ROOT=/app/staticfiles \
    PHOTONEST_DATA_ROOT=/data

ENTRYPOINT ["deploy/docker-entrypoint.sh"]
CMD ["api"]

# ---------------------------------------------------------------------------
# Web 前端的检查（scripts/remote-test.sh web）：接口类型、类型检查、lint、格式、单元测试、构建

FROM node:22-slim AS web-test

RUN mkdir -p /app/web && chown -R node:node /app
USER node
WORKDIR /app/web
COPY --chown=node:node web/package.json web/package-lock.json ./
RUN npm ci --no-audit --no-fund
# 检查 src/api/schema.d.ts 与导出的 OpenAPI 文档一致
COPY --chown=node:node docs/api /app/docs/api
COPY --chown=node:node web ./
CMD ["npm", "run", "check"]

# ---------------------------------------------------------------------------
# Web 前端构建产物，以及托管它的 Nginx（端到端测试用；生产目前挂载 WEB_DIST_DIR）

FROM node:22-slim AS web-build

WORKDIR /web
COPY web/package.json web/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY web ./
RUN npm run build

FROM nginx:stable AS web

COPY --from=web-build /web/dist /usr/share/nginx/html

# ---------------------------------------------------------------------------
# 端到端测试（scripts/remote-test.sh e2e）：Playwright 版本须与 web/package.json 中的一致

FROM mcr.microsoft.com/playwright:v1.65.2-noble AS e2e

WORKDIR /app/web
COPY web/package.json web/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY web ./
CMD ["npx", "playwright", "test"]
