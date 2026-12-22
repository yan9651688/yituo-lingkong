"""易拓 AI（Yituo）多协议模型适配器。

单一口径 `yituo:<model>` 使用用户的易拓 API 密钥调用 https://www.yituohub.si，
按模型族自动复用 Freefall 原生适配器：
- Claude -> Anthropic Messages (/v1/messages)
- Gemini -> Gemini Native (/v1beta/models/{model}:streamGenerateContent?alt=sse)
- Codex / GPT-5 -> 易拓兼容 Responses (/v1/responses，强制 store=false、无 max_output_tokens、顶层 instructions)
- 其他视觉模型 -> OpenAI Chat Completions (/v1/chat/completions)
"""

from __future__ import annotations

import json
from dataclasses import asdict
from typing import AsyncIterator, Sequence

import httpx

from ..yituo_ext import (
    YITUO_BASE_URL,
    infer_coordinate_space,
    infer_yituo_protocol,
    is_allowed_yituo_url,
    normalize_yituo_origin,
)
from ._http import _safe_error_text
from .anthropic import AnthropicProvider
from .base import Frame, Message, ProviderError, StreamTiming, ToolSpec, parse_retry_after
from .gemini import GeminiProvider
from .openai_compatible import OpenAICompatibleProvider
from .openai_responses import image_part


def build_yituo_responses_body(
    model: str,
    messages: list[Message],
    images: Sequence[Frame],
    tools: Sequence[ToolSpec] = (),
) -> dict:
    """按易拓 Codex/Responses 渠道硬约束构造请求体：
    1. 强制 store=False；
    2. 不发送 max_output_tokens（易拓 Codex 渠道拒绝该字段）；
    3. 将 system 消息提炼到顶层 instructions，不在 input 中保留 system 角色。
    """
    instructions_parts: list[str] = []
    input_items: list[dict] = []
    for m in messages:
        if m.role == "system":
            text = m.content.strip()
            if text:
                instructions_parts.append(text)
            continue
        input_items.append({"role": m.role, "content": m.content})

    if images:
        if not input_items or input_items[-1]["role"] != "user":
            input_items.append({"role": "user", "content": ""})
        text = input_items[-1]["content"]
        parts: list[dict] = [{"type": "input_text", "text": text}] if isinstance(text, str) and text else []
        parts.extend(image_part(f) for f in images)
        input_items[-1]["content"] = parts

    body: dict = {
        "model": model,
        "input": input_items,
        "stream": True,
        "store": False,
    }
    if instructions_parts:
        body["instructions"] = "\n\n".join(instructions_parts)
    if tools:
        body["tools"] = [{"type": "function", **asdict(t)} for t in tools]
    return body


class YituoResponsesProvider:
    """适配易拓 /v1/responses 约束的流式客户端。"""

    supports_images = True
    supports_audio_in = False

    def __init__(self, model: str, *, api_key: str, base_url: str):
        self.model = model
        self.name = f"yituo:{model}"
        self._key = api_key
        self.base_url = base_url.rstrip("/")
        self.timing = StreamTiming()
        self.coordinate_space = infer_coordinate_space(model)

    async def stream(
        self,
        messages: list[Message],
        *,
        images: Sequence[Frame] = (),
        tools: Sequence[ToolSpec] = (),
        max_tokens: int = 800,
    ) -> AsyncIterator[str]:
        del max_tokens  # 易拓 Codex Responses 渠道不接受 max_output_tokens
        self.timing = StreamTiming()
        body = build_yituo_responses_body(self.model, messages, images, tools)
        async with httpx.AsyncClient(timeout=60, follow_redirects=False) as client:
            async with client.stream(
                "POST",
                f"{self.base_url}/responses",
                headers={"Authorization": f"Bearer {self._key}"},
                json=body,
            ) as response:
                self.timing.mark_headers()
                host = httpx.URL(self.base_url).host
                if not response.is_success:
                    reason = _safe_error_text(await response.aread(), limit=200)
                    raise ProviderError(
                        f"HTTP {response.status_code} from {host}" + (f": {reason}" if reason else ""),
                        status=response.status_code,
                        retry_after=parse_retry_after(response.headers.get("retry-after")),
                    )
                saw_event = False
                async for line in response.aiter_lines():
                    if not line.startswith("data:"):
                        continue
                    data = line[5:].strip()
                    if data == "[DONE]":
                        self.timing.mark_done()
                        return
                    try:
                        event = json.loads(data)
                    except json.JSONDecodeError:
                        raise ProviderError(f"{host} sent a reply that is not valid JSON") from None
                    saw_event = True
                    kind = event.get("type") if isinstance(event, dict) else None
                    if kind == "response.output_text.delta":
                        self.timing.mark_token()
                        yield event["delta"]
                    elif kind == "response.completed":
                        self.timing.mark_done()
                        usage = (event.get("response") or {}).get("usage") or {}
                        self.timing.input_tokens = usage.get("input_tokens")
                        self.timing.output_tokens = usage.get("output_tokens")
                        return
                    elif kind in ("error", "response.failed", "response.incomplete", "response.refusal.done"):
                        raise ProviderError(f"Yituo Responses: {kind}")
                if not saw_event:
                    kind = response.headers.get("content-type", "").split(";")[0] or "no content type"
                    raise ProviderError(f"{host} sent no stream events (reply type {kind})")
                raise ProviderError("Responses stream ended prematurely")


class YituoProvider:
    """易拓 AI 统一看屏规划器入口（yituo:<model>）。"""

    supports_images = True
    supports_audio_in = False
    vendor = "yituo"

    def __init__(
        self,
        model: str,
        api_key: str | None,
        base_url: str = YITUO_BASE_URL,
        protocol: str | None = None,
    ):
        if not api_key:
            raise ProviderError("未登录易拓账号或缺少 YITUO_API_KEY")
        if not is_allowed_yituo_url(base_url):
            raise ProviderError("易拓接口地址校验失败，仅允许连接 https://www.yituohub.si")

        self.model = model.strip()
        self.name = f"yituo:{self.model}"
        self._key = api_key.strip()
        self.origin = normalize_yituo_origin(base_url)
        self.base_url = f"{self.origin}/v1"
        self.protocol = protocol or infer_yituo_protocol(self.model)
        self._delegate = self._build_delegate()
        self.coordinate_space = getattr(self._delegate, "coordinate_space", infer_coordinate_space(self.model))
        self.timing = StreamTiming()

    def _build_delegate(self):
        if self.protocol == "anthropic":
            return AnthropicProvider(self.model, self._key, f"{self.origin}/v1")
        if self.protocol == "gemini":
            return GeminiProvider(self.model, self._key, f"{self.origin}/v1beta")
        if self.protocol == "openai-responses":
            return YituoResponsesProvider(self.model, api_key=self._key, base_url=f"{self.origin}/v1")
        provider = OpenAICompatibleProvider(self.model, self._key, f"{self.origin}/v1", vendor="yituo")
        provider.coordinate_space = infer_coordinate_space(self.model)
        return provider

    async def stream(
        self,
        messages: list[Message],
        *,
        images: Sequence[Frame] = (),
        tools: Sequence[ToolSpec] = (),
        max_tokens: int = 800,
    ) -> AsyncIterator[str]:
        try:
            async for chunk in self._delegate.stream(
                messages,
                images=images,
                tools=tools,
                max_tokens=max_tokens,
            ):
                yield chunk
        finally:
            self.timing = getattr(self._delegate, "timing", self.timing)


def create(model: str, config) -> YituoProvider:
    return YituoProvider(
        model,
        config.api_key("yituo"),
        config.base_url("yituo") or YITUO_BASE_URL,
    )
