# Paperless-ngx + 中文 OCR 语言包
# 官方镜像仅内置 deu/eng/fra/ita/spa,中文需自行安装 tesseract 语言包。
FROM ghcr.io/paperless-ngx/paperless-ngx:2.18@sha256:3421ebe06ed27662d014046cf5089e612de853aae0c676a2bc72f73b38080e57

USER root
RUN apt-get update \
    && apt-get install -y --no-install-recommends tesseract-ocr-chi-sim \
    && rm -rf /var/lib/apt/lists/*
USER paperless
