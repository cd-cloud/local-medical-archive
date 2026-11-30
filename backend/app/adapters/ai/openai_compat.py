"""OpenAI 兼容提供方:支持 OpenAI、Kimi(Moonshot)及自定义兼容端点。

护栏(PRD §10.3 / ADR-0004):
- 远程调用必须 AI_ALLOW_REMOTE=true;base_url 指向本机/内网时不受此限;
- API Key 只存在于后端环境变量,不进入前端、日志与错误信息;
- 输出仅为建议草稿,必须经 ai_proposals + 人工确认才生效。
"""
from __future__ import annotations

import json
import re
from urllib.parse import urlparse

import httpx

from . import AIProposalDraft, AIUnavailableError

PROVIDER_PRESETS: dict[str, dict] = {
    "openai": {"base_url": "https://api.openai.com/v1", "default_model": "gpt-4o-mini"},
    "kimi": {"base_url": "https://api.moonshot.cn/v1", "default_model": "kimi-k2-0905-preview"},
    "custom": {"base_url": "", "default_model": ""},
}

_LOCAL_HOSTS = {"localhost", "127.0.0.1", "::1", "ollama", "host.docker.internal"}


def is_local_endpoint(base_url: str) -> bool:
    """仅本机/内网端点视为本地;解析失败一律按远程处理( fail-safe )。"""
    import ipaddress

    host = urlparse(base_url).hostname or ""
    if host in _LOCAL_HOSTS or host.endswith(".internal"):
        return True
    try:
        ip = ipaddress.ip_address(host)
    except ValueError:
        return False  # 域名(非 .internal)按远程处理
    # is_private 正确覆盖 10/8、172.16/12、192.168/16、loopback、link-local
    return ip.is_private or ip.is_loopback or ip.is_link_local


class OpenAICompatProvider:
    def __init__(self, *, provider: str, base_url: str, api_key: str, model: str,
                 allow_remote: bool, prompt_version: str = "v1", timeout: float = 60.0):
        preset = PROVIDER_PRESETS.get(provider, PROVIDER_PRESETS["custom"])
        self.provider_name = provider
        self._base_url = (base_url or preset["base_url"]).rstrip("/")
        self._api_key = api_key
        self._model = model or preset["default_model"]
        self._prompt_version = prompt_version
        self._timeout = timeout
        if not self._base_url:
            raise AIUnavailableError(f"提供方 {provider} 需要 AI_BASE_URL")
        if not self._model:
            raise AIUnavailableError(f"提供方 {provider} 需要 AI_MODEL")
        # 远程护栏:非本机/内网端点必须显式授权
        if not is_local_endpoint(self._base_url) and not allow_remote:
            raise AIUnavailableError(
                f"端点 {urlparse(self._base_url).hostname} 为远程服务,"
                "病历内容将离开本机;请在设置页勾选「我授权将单据 OCR 文本发送至该远程服务」"
                "(部署环境变量为 AI_ALLOW_REMOTE=true)"
            )
        if not self._api_key and not is_local_endpoint(self._base_url):
            raise AIUnavailableError("远程服务需要填写对应的 API Key(切换提供方后旧密钥不会复用)")

    @property
    def model_name(self) -> str:
        return self._model

    def propose(self, task_type: str, context: dict, output_schema: dict) -> AIProposalDraft:
        prompt = context.get("prompt")
        if not prompt:
            raise AIUnavailableError("缺少提示词")
        body: dict = {
            "model": self._model,
            "messages": [
                {"role": "system", "content": context.get("system", "")},
                {"role": "user", "content": prompt},
            ],
            "response_format": {"type": "json_object"},
        }
        # 部分模型(如 kimi-k3)只允许 temperature=1;不强制下发,由服务端默认
        if context.get("temperature") is not None:
            body["temperature"] = context["temperature"]
        headers = {"Authorization": f"Bearer {self._api_key}"} if self._api_key else {}
        try:
            resp = httpx.post(
                f"{self._base_url}/chat/completions",
                headers=headers,
                json=body,
                timeout=self._timeout,
            )
        except (httpx.ConnectError, httpx.ConnectTimeout) as exc:
            raise AIUnavailableError("无法连接到 AI 服务,请确认服务已启动且 API 地址(Base URL)正确") from exc
        except httpx.TimeoutException as exc:
            raise AIUnavailableError("AI 服务响应超时,请稍后重试或确认模型已加载完成") from exc
        except httpx.HTTPError as exc:
            raise AIUnavailableError(f"AI 服务请求失败: {type(exc).__name__}") from exc
        if resp.status_code != 200:
            # 不附带响应体(可能含内容),只给状态码
            if resp.status_code in (401, 403):
                raise AIUnavailableError(f"AI 服务鉴权失败(HTTP {resp.status_code}),请检查 API Key 是否正确")
            raise AIUnavailableError(f"AI 服务返回 HTTP {resp.status_code},请检查模型名称与服务状态")
        try:
            content = resp.json()["choices"][0]["message"]["content"]
            if isinstance(content, str):
                cleaned = content.strip()
                if cleaned.startswith("```"):
                    cleaned = re.sub(r"^```(?:json)?\s*", "", cleaned)
                    cleaned = re.sub(r"\s*```$", "", cleaned)
                payload = json.loads(cleaned)
            else:
                raise AIUnavailableError("AI 返回格式异常,未产生建议")
        except (KeyError, IndexError, TypeError, json.JSONDecodeError) as exc:
            raise AIUnavailableError("AI 返回格式异常,未产生建议") from exc
        if not isinstance(payload, dict):
            raise AIUnavailableError("AI 返回格式异常(非 JSON 对象),未产生建议")
        return AIProposalDraft(
            task_type=task_type,
            payload=payload,
            provider=self.provider_name,
            model=self._model,
            prompt_version=self._prompt_version,
        )
