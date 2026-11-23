"""AI 隔离:默认配置下任何 AI 调用都必须失败,不得发起网络请求。"""
import pytest

from app.adapters.ai import AIUnavailableError, NullAIProvider, get_ai_provider
from app.config import Settings


def test_default_settings_ai_off():
    s = Settings(_env_file=None)
    assert s.ai_enabled is False
    assert s.ai_provider == "none"
    assert s.ai_allow_remote is False


def test_null_provider_raises():
    provider = NullAIProvider()
    with pytest.raises(AIUnavailableError):
        provider.propose("summarize", context={}, output_schema={})


def test_get_ai_provider_always_null_in_v1():
    # 即使误开开关,M0/M1 也只返回 NullAIProvider
    s = Settings(_env_file=None, ai_enabled=True, ai_provider="ollama")
    assert isinstance(get_ai_provider(s), NullAIProvider)
