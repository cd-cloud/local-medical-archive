"""应用配置:全部来自环境变量 / .env,密钥只在后端可读。"""
from functools import lru_cache

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", env_file_encoding="utf-8", extra="ignore")

    # app_port / allow_lan / bind_addr 由 compose 消费,后端代码不读取
    app_timezone: str = "Asia/Shanghai"
    app_database_url: str = "sqlite:////data/assistant/app.db"
    app_data_dir: str = "/data"

    archive_backend: str = "paperless"
    paperless_base_url: str = "http://paperless:8000"
    paperless_api_token: str = "change-me"

    medical_analysis_provider: str = "rules"
    medme_analysis_enabled: bool = False
    medme_bridge_path: str = ""  # medme-parse-bridge 二进制路径
    medme_analysis_version: str = ""

    fhir_mapping_version: str = "r4-local-v1"

    max_upload_mb: int = 25

    ai_enabled: bool = False
    ai_provider: str = "none"
    ai_allow_remote: bool = False
    ai_base_url: str = ""
    ai_api_key: str = ""
    ai_model: str = ""
    ai_prompt_version: str = "v1"


@lru_cache
def get_settings() -> Settings:
    return Settings()
