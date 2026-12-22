"""易拓纯 GPT（gpt-codex 分组）模型适配器、禁 Claude 校验、坐标系与 STT 回归测试。"""

from __future__ import annotations

import httpx
import pytest

from freefall.audio.stt import OffSTT, OpenAITranscription, make_stt
from freefall.config import Config
from freefall.providers import get_provider
from freefall.providers.base import Frame, Message, ProviderError
from freefall.providers.openai_compatible import OpenAICompatibleProvider
from freefall.providers.yituo import YituoProvider, YituoResponsesProvider, build_yituo_responses_body
from freefall.redact import redact
from freefall.yituo_ext import (
    YITUO_BASE_URL,
    YituoAuthExpiredError,
    fetch_yituo_models,
    infer_yituo_protocol,
)


def test_yituo_provider_routes_gpt_and_blocks_claude(monkeypatch):
    monkeypatch.setenv("YITUO_API_KEY", "sk-yituo-secret-token-9999")
    cfg = Config()

    p_gpt6 = get_provider("yituo:gpt-6.1-sol", cfg)
    assert isinstance(p_gpt6, YituoProvider)
    assert isinstance(p_gpt6._delegate, YituoResponsesProvider)
    assert p_gpt6._delegate.base_url == "https://www.yituohub.si/v1"
    assert p_gpt6.coordinate_space == "pixels"

    p_gpt5 = get_provider("yituo:gpt-5.6-luna", cfg)
    assert isinstance(p_gpt5._delegate, YituoResponsesProvider)
    assert p_gpt5.coordinate_space == "pixels"

    p_gpt4 = get_provider("yituo:gpt-4o", cfg)
    assert isinstance(p_gpt4._delegate, OpenAICompatibleProvider)
    assert p_gpt4._delegate.base_url == "https://www.yituohub.si/v1"

    with pytest.raises(ProviderError, match="不支持 Claude"):
        get_provider("yituo:claude-sonnet-4-5", cfg)


def test_yituo_provider_refuses_foreign_base_url(monkeypatch):
    monkeypatch.setenv("YITUO_API_KEY", "sk-yituo-secret-token-9999")
    cfg = Config()
    cfg.base_urls["yituo"] = "https://evil.example/v1"
    with pytest.raises(ProviderError, match="yituohub.si"):
        get_provider("yituo:gpt-6.1-sol", cfg)


def test_yituo_responses_payload_honors_codex_constraints():
    frame = Frame(jpeg=b"\xff\xd8\xff\xd9", width=1280, height=720, t=0.0)
    body = build_yituo_responses_body(
        "gpt-6.1-sol",
        [Message("system", "Plan clicks."), Message("user", "Click Search")],
        [frame],
    )
    assert body["store"] is False
    assert "max_output_tokens" not in body
    assert body["instructions"] == "Plan clicks."
    assert len(body["input"]) == 1
    assert body["input"][0]["role"] == "user"
    assert any(part.get("type") == "input_image" for part in body["input"][0]["content"])


def test_fetch_yituo_models_only_allows_gpt_vision_and_blocks_claude():
    def handler(request: httpx.Request) -> httpx.Response:
        assert request.url == httpx.URL(f"{YITUO_BASE_URL}/models")
        if request.headers.get("authorization") == "Bearer sk-expired":
            return httpx.Response(401, json={"error": {"message": "invalid token"}})
        return httpx.Response(
            200,
            json={
                "data": [
                    {"id": "gpt-image-2", "owned_by": "openai"},
                    {"id": "codex-auto-review", "owned_by": "openai"},
                    {"id": "whisper-1", "owned_by": "openai"},
                    {"id": "claude-sonnet-4-5", "owned_by": "anthropic"},
                    {"id": "gemini-2.5-flash", "owned_by": "google"},
                    {"id": "gpt-5.5", "owned_by": "openai"},
                    {"id": "gpt-6-sol", "owned_by": "openai"},
                    {"id": "gpt-6.1-sol", "owned_by": "openai"},
                ]
            },
        )

    transport = httpx.MockTransport(handler)
    models = fetch_yituo_models("sk-valid", transport=transport)
    ids = [m.id for m in models]
    assert ids == ["gpt-6.1-sol", "gpt-6-sol", "gpt-5.5"]
    assert all("claude" not in m for m in ids)
    assert infer_yituo_protocol("gpt-6.1-sol", "openai", ("openai",)) == "openai-responses"

    with pytest.raises(YituoAuthExpiredError):
        fetch_yituo_models("sk-expired", transport=transport)


def test_yituo_stt_defaults_to_off_for_apple_fallback_and_secret_redaction(monkeypatch):
    monkeypatch.setenv("YITUO_API_KEY", "custom_yituo_secret_value_abc123")
    cfg = Config()

    stt_default = make_stt("yituo:auto", cfg)
    assert isinstance(stt_default, OffSTT)

    stt_audio = make_stt("yituo:whisper-1", cfg)
    assert isinstance(stt_audio, OpenAITranscription)
    assert stt_audio.base_url == "https://www.yituohub.si/v1"

    assert "custom_yituo_secret_value_abc123" not in redact("failed with custom_yituo_secret_value_abc123")
