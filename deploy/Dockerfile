# PhotoNest 服务端镜像：api / worker / beat 共用
#
# 构建（在仓库根目录）：docker compose -f deploy/docker-compose.yml build
# 阶段：base（系统依赖）→ test（开发依赖，供 scripts/test.sh 使用）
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
# Web 前端的检查（scripts/test.sh web）：接口类型、类型检查、lint、格式、单元测试、构建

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
# Web 前端构建产物，以及托管它的 Nginx（生产与端到端测试共用）

FROM node:22-slim AS web-build

WORKDIR /web
COPY web/package.json web/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY web ./
RUN npm run build

FROM nginx:stable AS web

COPY --from=web-build /web/dist /usr/share/nginx/html

# ---------------------------------------------------------------------------
# 端到端测试（scripts/test.sh e2e）：Playwright 版本须与 web/package.json 中的一致

FROM mcr.microsoft.com/playwright:v1.65.2-noble AS e2e

WORKDIR /app/web
COPY web/package.json web/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY web ./
CMD ["npx", "playwright", "test"]

# ---------------------------------------------------------------------------
# iOS 业务代码（mobile/native/PhotoNestKit）在 Linux 上的检查（scripts/test.sh ios）：
# 生成的接口代码与 OpenAPI 文档一致、编译、单元测试。Swift 版本与 Xcode 26 一致。
# 依赖 PhotoKit/UIKit 的部分只能在 macOS 上编译，见 CI 的 ios-macos 任务。

FROM swift:6.2-noble AS ios-test

# GRDB（本地备份数据库）在 Linux 上链接系统的 SQLite
RUN apt-get update && apt-get install -y --no-install-recommends libsqlite3-dev && rm -rf /var/lib/apt/lists/*

# 接口代码生成工具（swift-openapi-generator），单独一层缓存
WORKDIR /app/mobile/native/Tools
COPY mobile/native/Tools/Package.swift mobile/native/Tools/Package.resolved ./
RUN swift build -c release --product swift-openapi-generator 2>&1 | tail -1
# 业务代码的依赖
WORKDIR /app/mobile/native/PhotoNestKit
COPY mobile/native/PhotoNestKit/Package.swift mobile/native/PhotoNestKit/Package.resolved ./
RUN swift package resolve
COPY docs/api /app/docs/api
COPY mobile/native/check-linux.sh /app/mobile/native/
COPY mobile/native/PhotoNestKit ./
CMD ["/app/mobile/native/check-linux.sh"]

# ---------------------------------------------------------------------------
# App 界面（Flutter，mobile/，文档 07）
# ---------------------------------------------------------------------------
# 格式、静态检查、单元测试与 Widget 测试，以及生成代码（Pigeon、接口客户端）一致。
# 编译 iOS 只能在 macOS 上，见 .github/workflows/ios.yml。
# Flutter 版本与 .github/workflows/ios.yml、mobile/README.md 一致，三处一起升级。

FROM debian:trixie-slim AS flutter
ARG FLUTTER_VERSION=3.50.2
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl git unzip xz-utils \
    && rm -rf /var/lib/apt/lists/*
RUN curl -fsSL "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz" \
    | tar -xJ -C /opt \
    && git config --global --add safe.directory /opt/flutter \
    && /opt/flutter/bin/flutter config --no-analytics --no-cli-animations \
    && /opt/flutter/bin/dart --disable-analytics \
    && /opt/flutter/bin/flutter precache --universal --no-android --no-ios --no-web --no-linux \
    && /opt/flutter/bin/flutter --version
ENV PATH=/opt/flutter/bin:/opt/flutter/bin/cache/dart-sdk/bin:$PATH \
    PUB_CACHE=/opt/pub-cache

FROM flutter AS app-test
WORKDIR /app/mobile
# 依赖单独一层缓存
COPY mobile/pubspec.yaml mobile/pubspec.lock ./
RUN flutter pub get
# ThumbHash 解码的测试向量（与服务端、Web 共用），放在与仓库中相同的相对位置
COPY tests/data/thumbhash_vectors.json /app/tests/data/
COPY mobile ./
CMD ["tool/check.sh"]

# 在开发机上看界面：编译 Linux 桌面版（scripts/app-linux.sh），产物在宿主机上直接运行。
# 与开发机同为 Debian trixie，链接的 GTK 等库宿主机上都有，不用在宿主机安装编译工具。
FROM flutter AS app-linux
RUN apt-get update \
    && apt-get install -y --no-install-recommends clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev \
    && rm -rf /var/lib/apt/lists/*
RUN flutter config --enable-linux-desktop >/dev/null && flutter precache --linux
