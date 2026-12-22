"""易拓多协议模型适配器、模型目录过滤、坐标系与 STT 回归测试。"""

from __future__ import annotations

import httpx
import pytest

from freefall.audio.stt import GeminiTranscription, OpenAITranscription, make_stt
from freefall.config import Config
from freefall.providers import get_provider
from freefall.providers.anthropic import AnthropicProvider
from freefall.providers.base import Frame, Message, ProviderError
from freefall.providers.gemini import GeminiProvider
from freefall.providers.openai_compatible import OpenAICompatibleProvider
from freefall.providers.yituo import YituoProvider, YituoResponsesProvider, build_yituo_responses_body
from freefall.redact import redact
from freefall.yituo_ext import (
    YITUO_BASE_URL,
    YituoAuthExpiredError,
    fetch_yituo_models,
    infer_yituo_protocol,
)


def test_yituo_provider_routes_to_native_delegates(monkeypatch):
    monkeypatch.setenv("YITUO_API_KEY", "sk-yituo-secret-token-9999")
    cfg = Config()

    p_claude = get_provider("yituo:claude-sonnet-4-5", cfg)
    assert isinstance(p_claude, YituoProvider)
    assert isinstance(p_claude._delegate, AnthropicProvider)
    assert p_claude._delegate.base_url == "https://www.yituohub.si/v1"
    assert p_claude.coordinate_space == "pixels"

    p_gemini = get_provider("yituo:gemini-2.5-flash", cfg)
    assert isinstance(p_gemini._delegate, GeminiProvider)
    assert p_gemini._delegate.base_url == "https://www.yituohub.si/v1beta"
    assert p_gemini.coordinate_space == "norm1000"

    p_codex = get_provider("yituo:gpt-5.2-codex", cfg)
    assert isinstance(p_codex._delegate, YituoResponsesProvider)
    assert p_codex._delegate.base_url == "https://www.yituohub.si/v1"
    assert p_codex.coordinate_space == "pixels"

    p_qwen = get_provider("yituo:qwen3-vl-72b", cfg)
    assert isinstance(p_qwen._delegate, OpenAICompatibleProvider)
    assert p_qwen._delegate.base_url == "https://www.yituohub.si/v1"
    assert p_qwen.coordinate_space == "norm1000"


def test_yituo_provider_refuses_foreign_base_url(monkeypatch):
    monkeypatch.setenv("YITUO_API_KEY", "sk-yituo-secret-token-9999")
    cfg = Config()
    cfg.base_urls["yituo"] = "https://evil.example/v1"
    with pytest.raises(ProviderError, match="yituohub.si"):
        get_provider("yituo:claude-sonnet-4-5", cfg)


def test_yituo_responses_payload_honors_codex_constraints():
    frame = Frame(jpeg=b"\xff\xd8\xff\xd9", width=1280, height=720, t=0.0)
    body = build_yituo_responses_body(
        "gpt-5.2-codex",
        [Message("system", "Plan clicks."), Message("user", "Click Search")],
        [frame],
    )
    assert body["store"] is False
    assert "max_output_tokens" not in body
    assert body["instructions"] == "Plan clicks."
    assert len(body["input"]) == 1
    assert body["input"][0]["role"] == "user"
    assert any(part.get("type") == "input_image" for part in body["input"][0]["content"])


def test_fetch_yituo_models_filters_non_vision_and_handles_401():
    def handler(request: httpx.Request) -> httpx.Response:
        assert request.url == httpx.URL(f"{YITUO_BASE_URL}/models")
        if request.headers.get("authorization") == "Bearer sk-expired":
            return httpx.Response(401, json={"error": {"message": "invalid token"}})
        return httpx.Response(
            200,
            json={
                "data": [
                    {"id": "gpt-image-1", "owned_by": "openai"},
                    {"id": "whisper-1", "owned_by": "openai"},
                    {"id": "text-embedding-3-large", "owned_by": "openai"},
                    {"id": "qwen3-vl-72b", "owned_by": "qwen"},
                    {"id": "gpt-5.2-codex", "owned_by": "codex", "supported_endpoint_types": ["openai-response"]},
                    {"id": "gemini-2.5-flash", "owned_by": "google", "supported_endpoint_types": ["gemini"]},
                    {"id": "claude-haiku-4-5", "owned_by": "anthropic", "supported_endpoint_types": ["anthropic"]},
                ]
            },
        )

    transport = httpx.MockTransport(handler)
    models = fetch_yituo_models("sk-valid", transport=transport)
    ids = [m.id for m in models]
    assert ids == ["claude-haiku-4-5", "gemini-2.5-flash", "gpt-5.2-codex", "qwen3-vl-72b"]
    assert infer_yituo_protocol("claude-haiku-4-5", "anthropic", ("anthropic",)) == "anthropic"
    assert infer_yituo_protocol("gpt-5.2-codex", "codex", ("openai-response",)) == "openai-responses"

    with pytest.raises(YituoAuthExpiredError):
        fetch_yituo_models("sk-expired", transport=transport)


def test_yituo_stt_and_secret_redaction(monkeypatch):
    monkeypatch.setenv("YITUO_API_KEY", "custom_yituo_secret_value_abc123")
    cfg = Config()

    stt_gemini = make_stt("yituo:gemini-2.5-flash", cfg)
    assert isinstance(stt_gemini, GeminiTranscription)
    assert stt_gemini.base_url == "https://www.yituohub.si/v1beta"

    stt_audio = make_stt("yituo:whisper-1", cfg)
    assert isinstance(stt_audio, OpenAITranscription)
    assert stt_audio.base_url == "https://www.yituohub.si/v1"

    assert "custom_yituo_secret_value_abc123" not in redact("failed with custom_yituo_secret_value_abc123")
