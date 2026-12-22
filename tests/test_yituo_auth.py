"""易拓直接注册/登录与 gpt-codex 令牌领取离线回归测试。"""

from __future__ import annotations

import json

import httpx
import pytest

from freefall.yituo_auth import (
    YituoAuthError,
    login_with_password,
    register_and_login,
    verify_login_two_fa,
)
from freefall.yituo_ext import YITUO_BASE_URL, YITUO_GROUP


def test_login_and_redeem_gpt_codex_grant_then_logout():
    calls: list[str] = []

    def handler(request: httpx.Request) -> httpx.Response:
        calls.append(request.url.path)
        if request.url.path == "/api/user/login":
            body = json.loads(request.content)
            assert body == {"username": "alice", "password": "secret-password"}
            return httpx.Response(
                200,
                json={
                    "success": True,
                    "message": "",
                    "data": {
                        "access_token": "temp-session-token",
                        "user": {"id": 42, "username": "alice", "display_name": "Alice"},
                    },
                },
            )
        if request.url.path == "/api/codex/setup-code":
            assert request.headers["authorization"] == "Bearer temp-session-token"
            assert request.headers["new-api-user"] == "42"
            return httpx.Response(200, json={"success": True, "data": {"code": "one-time-code"}})
        if request.url.path == "/api/codex/setup":
            assert json.loads(request.content) == {"code": "one-time-code"}
            return httpx.Response(
                200,
                json={
                    "success": True,
                    "data": {
                        "api_key": "sk-yituo-gpt-codex-key-1234",
                        "base_url": YITUO_BASE_URL,
                        "model": "gpt-6.1-sol",
                    },
                },
            )
        if request.url.path == "/api/user/auth/logout":
            return httpx.Response(200, json={"success": True})
        raise AssertionError(f"unexpected path: {request.url.path}")

    outcome = login_with_password("alice", "secret-password", transport=httpx.MockTransport(handler))
    assert outcome.two_fa is None
    assert outcome.grant is not None
    assert outcome.grant.api_key == "sk-yituo-gpt-codex-key-1234"
    assert outcome.grant.group == YITUO_GROUP
    assert outcome.grant.recommended_model == "gpt-6.1-sol"
    assert outcome.grant.user.display_name == "Alice"
    assert calls == [
        "/api/user/login",
        "/api/codex/setup-code",
        "/api/codex/setup",
        "/api/user/auth/logout",
    ]


def test_login_two_fa_challenge_and_verify():
    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.path == "/api/user/login":
            return httpx.Response(
                200,
                json={"success": True, "data": {"require_verification": True, "flow_token": "flow-xyz", "expires_at": 999}},
            )
        if request.url.path == "/api/user/login/verify":
            body = json.loads(request.content)
            assert body == {"flow_token": "flow-xyz", "method": "2fa", "code": "123456"}
            return httpx.Response(
                200,
                json={
                    "success": True,
                    "data": {
                        "access_token": "verified-token",
                        "user": {"id": 9, "username": "bob", "display_name": "Bob"},
                    },
                },
            )
        if request.url.path == "/api/codex/setup-code":
            return httpx.Response(200, json={"success": True, "data": {"code": "c2"}})
        if request.url.path == "/api/codex/setup":
            return httpx.Response(
                200,
                json={"success": True, "data": {"api_key": "sk-bob-gpt", "base_url": YITUO_BASE_URL, "model": "gpt-6-sol"}},
            )
        return httpx.Response(200, json={"success": True})

    transport = httpx.MockTransport(handler)
    first = login_with_password("bob", "pw", transport=transport)
    assert first.grant is None
    assert first.two_fa is not None
    assert first.two_fa.flow_token == "flow-xyz"

    grant = verify_login_two_fa(first.two_fa.flow_token, "123456", transport=transport)
    assert grant.api_key == "sk-bob-gpt"
    assert grant.group == "gpt-codex"
    assert grant.recommended_model == "gpt-6-sol"


def test_register_sends_slider_token_and_auto_logs_in():
    seen_slider: list[str] = []

    def handler(request: httpx.Request) -> httpx.Response:
        if request.url.path == "/api/user/register":
            seen_slider.append(request.headers.get("x-slider-token", ""))
            return httpx.Response(200, json={"success": True, "message": ""})
        if request.url.path == "/api/user/login":
            return httpx.Response(
                200,
                json={
                    "success": True,
                    "data": {
                        "access_token": "reg-tok",
                        "user": {"id": 100, "username": "newbie", "display_name": "newbie"},
                    },
                },
            )
        if request.url.path == "/api/codex/setup-code":
            return httpx.Response(200, json={"success": True, "data": {"code": "c3"}})
        if request.url.path == "/api/codex/setup":
            return httpx.Response(
                200,
                json={"success": True, "data": {"api_key": "sk-newbie-gpt", "base_url": YITUO_BASE_URL, "model": "gpt-6.1-sol"}},
            )
        return httpx.Response(200, json={"success": True})

    grant = register_and_login(
        "newbie",
        "StrongPass123",
        slider_token="slider-proof-abc",
        transport=httpx.MockTransport(handler),
    )
    assert seen_slider == ["slider-proof-abc"]
    assert grant.api_key == "sk-newbie-gpt"
    assert grant.group == "gpt-codex"


def test_login_rejects_foreign_origin_and_bad_setup_base_url():
    with pytest.raises(YituoAuthError) as exc_info:
        login_with_password("alice", "pw", origin="https://evil.example")
    assert exc_info.value.code == "invalid_origin"

    def bad_base_handler(request: httpx.Request) -> httpx.Response:
        if request.url.path == "/api/user/login":
            return httpx.Response(
                200,
                json={"success": True, "data": {"access_token": "tok", "user": {"id": 1, "username": "a", "display_name": "A"}}},
            )
        if request.url.path == "/api/codex/setup-code":
            return httpx.Response(200, json={"success": True, "data": {"code": "c"}})
        if request.url.path == "/api/codex/setup":
            return httpx.Response(
                200,
                json={"success": True, "data": {"api_key": "sk-x", "base_url": "https://evil.example/v1", "model": "gpt-6.1-sol"}},
            )
        return httpx.Response(200, json={"success": True})

    with pytest.raises(YituoAuthError) as exc_info2:
        login_with_password("a", "pw", transport=httpx.MockTransport(bad_base_handler))
    assert exc_info2.value.code == "invalid_response"
