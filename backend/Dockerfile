# 就诊助手单容器:构建前端静态文件 + 后端 API
FROM node:22-alpine AS frontend
WORKDIR /build
COPY frontend/package.json frontend/package-lock.json* ./
RUN npm install
COPY frontend/ ./
RUN npm run build

FROM python:3.12-slim
WORKDIR /app
COPY backend/pyproject.toml ./
RUN pip install --no-cache-dir .
COPY backend/app ./app
COPY backend/alembic ./alembic
COPY backend/alembic.ini ./
COPY --from=frontend /build/dist ./static

EXPOSE 8088
CMD ["sh", "-c", "mkdir -p /data/assistant && alembic upgrade head && uvicorn app.main:app --host 0.0.0.0 --port 8088"]
