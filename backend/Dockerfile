# 就诊助手单容器:MedMe 解析桥接 + 前端静态文件 + 后端 API
# 基础镜像固定官方多架构 manifest digest(R-05 可复现构建);升级时用 docker buildx imagetools inspect <tag> 核对后更新
FROM rust:1-slim-bookworm@sha256:e7e97f5b70b6b2ddad4aa07a235d2cf56863618ea254483aebf9e93fbac6f3bc AS medme
ARG MEDME_COMMIT=9c9251d7abb80472b2bfcef51ea8552ae1628e90
RUN apt-get update \
    && apt-get install -y --no-install-recommends git ca-certificates build-essential pkg-config \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /build
RUN git clone --filter=blob:none https://github.com/Chesterguan/medme.git .tools/medme-src \
    && git -C .tools/medme-src checkout "$MEDME_COMMIT"
COPY bridge/medme-parse/Cargo.toml bridge/medme-parse/Cargo.lock bridge/medme-parse/SOURCE.md ./bridge/medme-parse/
COPY bridge/medme-parse/src ./bridge/medme-parse/src
RUN cargo build --release --locked --manifest-path bridge/medme-parse/Cargo.toml \
    && mkdir -p /opt/medme/bridge-src \
    && cp bridge/medme-parse/target/release/medme-parse-bridge /opt/medme/ \
    && cp .tools/medme-src/LICENSE /opt/medme/LICENSE \
    && cp bridge/medme-parse/SOURCE.md /opt/medme/SOURCE.md \
    && cp -r bridge/medme-parse/Cargo.toml bridge/medme-parse/Cargo.lock bridge/medme-parse/src /opt/medme/bridge-src/

FROM node:22-alpine@sha256:4e5e4d771c83a7427bf92fa7706b43a3bb0e0374ff2583319a4af2e46e05e694 AS frontend
WORKDIR /build
COPY frontend/package.json frontend/package-lock.json ./
RUN npm ci
COPY frontend/ ./
RUN npm run build

FROM python:3.12-slim@sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016
WORKDIR /app
ENV MEDME_BRIDGE_PATH=/opt/medme/medme-parse-bridge
COPY --from=medme /opt/medme /opt/medme
COPY backend/pyproject.toml backend/constraints.txt ./
RUN pip install --no-cache-dir -c constraints.txt .
COPY backend/app ./app
COPY shared ./shared
COPY backend/alembic ./alembic
COPY backend/alembic.ini ./
COPY --from=frontend /build/dist ./static

EXPOSE 8088
CMD ["sh", "-c", "mkdir -p /data/assistant && alembic upgrade head && uvicorn app.main:app --host 0.0.0.0 --port 8088"]
