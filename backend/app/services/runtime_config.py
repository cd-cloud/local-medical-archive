"""运行时 AI 配置:环境变量作为初始默认,界面修改持久化到后端 SQLite。"""
from __future__ import annotations

import time
from datetime import datetime, timezone

from sqlalchemy.orm import Session

from ..adapters.ai import AIProvider, AIUnavailableError, NullAIProvider
from ..adapters.ai.openai_compat import OpenAICompatProvider, PROVIDER_PRESETS
from ..config import get_settings
from ..models import AppSetting

AI_SETTING_KEY = "ai_config"
_VALID_PROVIDERS = {"none", "openai", "kimi", "deepseek", "custom"}


def get_effective_ai_config(db: Session) -> dict:
    s = get_settings()
    cfg = {
        "enabled": bool(s.ai_enabled),
        "provider": s.ai_provider or "none",
        "base_url": s.ai_base_url or "",
        "api_key": s.ai_api_key or "",
        "model": s.ai_model or "",
        "allow_remote": bool(s.ai_allow_remote),
        "prompt_version": s.ai_prompt_version or "v1",
        "source": "env",
    }
    row = db.get(AppSetting, AI_SETTING_KEY)
    if row and isinstance(row.value_json, dict):
        for k in ("enabled", "provider", "base_url", "api_key", "model", "allow_remote"):
            if k in row.value_json:
                cfg[k] = row.value_json[k]
        cfg["source"] = "database"
    return cfg


def mask_api_key(key: str) -> str:
    if not key:
        return ""
    if len(key) <= 6:
        return "****"
    return f"{key[:3]}****{key[-4:]}"


def public_ai_config(cfg: dict) -> dict:
    preset = PROVIDER_PRESETS.get(cfg["provider"], {})
    return {
        "enabled": bool(cfg["enabled"]),
        "provider": cfg["provider"],
        "base_url": cfg["base_url"] or preset.get("base_url", ""),
        "model": cfg["model"] or preset.get("default_model", ""),
        "allow_remote": bool(cfg["allow_remote"]),
        "has_api_key": bool(cfg["api_key"]),
        "api_key_masked": mask_api_key(cfg["api_key"]),
        "source": cfg["source"],
    }


def build_provider_from_config(cfg: dict) -> AIProvider:
    if not cfg.get("enabled") or cfg.get("provider") in ("", "none"):
        return NullAIProvider()
    return OpenAICompatProvider(
        provider=cfg["provider"],
        base_url=cfg.get("base_url") or "",
        api_key=cfg.get("api_key") or "",
        model=cfg.get("model") or "",
        allow_remote=bool(cfg.get("allow_remote")),
        prompt_version=cfg.get("prompt_version") or "v1",
    )


def get_ai_provider_for_db(db: Session) -> AIProvider:
    return build_provider_from_config(get_effective_ai_config(db))


def _effective_url(provider: str, base_url: str) -> str:
    preset = PROVIDER_PRESETS.get(provider, {})
    return (base_url or preset.get("base_url", "")).strip().rstrip("/")


def resolve_api_key(
    current: dict,
    *,
    provider: str,
    base_url: str,
    api_key: str | None,
    clear_api_key: bool = False,
) -> str:
    """密钥不跨提供方/端点复用:切换端点且未显式输入新 Key 时清空旧 Key。"""
    if clear_api_key:
        return ""
    if api_key and api_key.strip():
        return api_key.strip()
    endpoint_changed = (
        current.get("provider") != provider
        or _effective_url(current.get("provider", ""), current.get("base_url") or "")
        != _effective_url(provider, base_url)
    )
    return "" if endpoint_changed else (current.get("api_key") or "")


def save_ai_config(
    db: Session,
    *,
    enabled: bool,
    provider: str,
    base_url: str,
    api_key: str | None,
    clear_api_key: bool,
    model: str,
    allow_remote: bool,
) -> dict:
    if provider not in _VALID_PROVIDERS:
        raise ValueError("不支持的 AI 提供方")
    current = get_effective_ai_config(db)
    key = resolve_api_key(
        current, provider=provider, base_url=base_url,
        api_key=api_key, clear_api_key=clear_api_key,
    )
    if enabled and provider != "none" and not key and current.get("api_key") and not clear_api_key:
        from ..adapters.ai.openai_compat import is_local_endpoint

        if not is_local_endpoint(_effective_url(provider, base_url)):
            raise ValueError("已切换 AI 提供方或地址,请填写该服务对应的 API Key(旧密钥不会跨服务复用)")

    candidate = {
        **current,
        "enabled": bool(enabled),
        "provider": provider,
        "base_url": (base_url or "").strip(),
        "api_key": key,
        "model": (model or "").strip(),
        "allow_remote": bool(allow_remote),
    }
    # 保存前跑一遍构造护栏,非法配置(如远程未授权、缺模型)直接拒绝
    build_provider_from_config(candidate)

    row = db.get(AppSetting, AI_SETTING_KEY)
    payload = {k: candidate[k] for k in ("enabled", "provider", "base_url", "api_key", "model", "allow_remote")}
    if row is None:
        row = AppSetting(key=AI_SETTING_KEY, value_json=payload, updated_at=datetime.now(timezone.utc))
        db.add(row)
    else:
        row.value_json = payload
        row.updated_at = datetime.now(timezone.utc)
    db.commit()
    return public_ai_config(get_effective_ai_config(db))


def test_ai_connection(cfg: dict) -> dict:
    """发起一次最小真实请求验证连通性;不写入任何业务数据,不回传密钥。"""
    provider = build_provider_from_config(cfg)
    if isinstance(provider, NullAIProvider):
        raise AIUnavailableError("AI 未启用,请先开启并选择提供方")
    started = time.monotonic()
    draft = provider.propose(
        "connection_test",
        {
            "system": "你是连通性测试助手,只输出 JSON。",
            "prompt": '请仅返回 JSON {"ok": true}。',
        },
        {},
    )
    elapsed_ms = int((time.monotonic() - started) * 1000)
    return {
        "ok": True,
        "provider": draft.provider,
        "model": draft.model,
        "elapsed_ms": elapsed_ms,
    }
