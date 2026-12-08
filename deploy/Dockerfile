# PhotoNest 服务端镜像：api / worker / beat 共用
#
# 构建（在仓库根目录）：docker compose -f deploy/docker-compose.yml build
# 阶段：base（系统依赖）→ test（开发依赖，供 scripts/remote-test.sh 使用）
#                       → runtime（生产镜像，最后一个阶段，默认构建目标）

FROM ghcr.io/astral-sh/uv:0.13 AS uv

FROM python:3.12-slim-bookworm AS base

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PYTHON_DOWNLOADS=never \
    UV_PROJECT_ENVIRONMENT=/opt/venv \
    PATH=/opt/venv/bin:$PATH

# intel-media-va-driver-non-free 在 Debian 的 non-free 源中，N100 核显（Alder Lake-N）需要它。
# 注意：Debian 自带的 ffmpeg 能用 VAAPI；能否用 QSV 是 M0 的验证项之一，
# 不行的话改用 jellyfin-ffmpeg（自带 oneVPL 与较新的 Intel 驱动）。
RUN sed -i 's/^Components: main$/Components: main non-free non-free-firmware/' \
        /etc/apt/sources.list.d/debian.sources \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
        libpq5 \
        libvips42 \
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
