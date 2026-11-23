"""AIProvider 接口与 NullAIProvider。

首版只实现 NullAIProvider:不安装模型、不调用任何 AI API、不启动 AI 容器。
未来本地/远程提供方通过同一接口接入;远程必须单独授权(AI_ALLOW_REMOTE)。
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Protocol, runtime_checkable


@dataclass
class AIProposalDraft:
    task_type: str
    payload: dict = field(default_factory=dict)
    provider: str = "none"
    model: str | None = None
    prompt_version: str | None = None


@runtime_checkable
class AIProvider(Protocol):
    provider_name: str

    def propose(self, task_type: str, context: dict, output_schema: dict) -> AIProposalDraft:
        """生成建议草稿。任何实现都必须只产出草稿,经 ai_proposals + 人工确认后才生效。"""
        ...


class AIUnavailableError(Exception):
    """AI 未启用或提供方不可用。"""


class NullAIProvider:
    """默认提供方:AI 关闭。任何调用都明确失败,绝不静默返回伪造结果。"""

    provider_name = "none"

    def propose(self, task_type: str, context: dict, output_schema: dict) -> AIProposalDraft:
        raise AIUnavailableError(
            "AI 未启用(AI_ENABLED=false)。首版所有功能不依赖 AI;"
            "如未来启用,建议将经过 ai_proposals 与人工确认。"
        )


def get_ai_provider(settings) -> AIProvider:
    """按配置返回提供方。

    - AI_ENABLED=false 或 AI_PROVIDER=none → NullAIProvider(任何调用显式失败);
    - 启用时返回 OpenAICompatProvider(OpenAI/Kimi/自定义兼容端点),
      远程端点必须 AI_ALLOW_REMOTE=true,否则构造即失败。
    """
    if not settings.ai_enabled or settings.ai_provider in ("", "none"):
        return NullAIProvider()
    from .openai_compat import OpenAICompatProvider

    return OpenAICompatProvider(
        provider=settings.ai_provider,
        base_url=settings.ai_base_url,
        api_key=settings.ai_api_key,
        model=settings.ai_model,
        allow_remote=settings.ai_allow_remote,
        prompt_version=settings.ai_prompt_version,
    )
