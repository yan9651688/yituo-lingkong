"""易拓 OAuth 2.0 设备授权状态机离线回归测试（覆盖 YITUO_APP_AUTH_AGENT.md §9 验收清单）。"""

from __future__ import annotations

import json
import threading

import httpx
import pytest

from freefall.yituo_auth import (
    DeviceAuthStart,
    YituoAuthError,
    build_yituo_browser_links,
    sign_in_with_yituo,
)
from freefall.yituo_ext import YITUO_APP_ID, YITUO_BASE_URL, YITUO_ORIGIN


def _device(code: str = "BCDF-GHJK", origin: str = YITUO_ORIGIN) -> DeviceAuthStart:
    return DeviceAuthStart(
        device_code="secret-device-code-never-logged",
        user_code=code,
        verification_uri=f"{origin}/app-authorize",
        verification_uri_complete=f"{origin}/app-authorize?code={code}",
        expires_in=600,
        interval=5,
    )


def test_browser_links_with_and_without_invite():
    links_plain = build_yituo_browser_links(_device())
    assert links_plain.login == "https://www.yituohub.si/sign-in?redirect=%2Fapp-authorize%3Fcode%3DBCDF-GHJK"
    assert links_plain.register == "https://www.yituohub.si/sign-up?redirect=%2Fapp-authorize%3Fcode%3DBCDF-GHJK"

    links_aff = build_yituo_browser_links(_device(), invite_url="https://www.yituohub.si/sign-up?aff=TEAM42")
    assert links_aff.login == "https://www.yituohub.si/sign-in?aff=TEAM42&redirect=%2Fapp-authorize%3Fcode%3DBCDF-GHJK"
    assert links_aff.register == "https://www.yituohub.si/sign-up?aff=TEAM42&redirect=%2Fapp-authorize%3Fcode%3DBCDF-GHJK"


def test_browser_links_reject_foreign_origin_or_bad_invite():
    with pytest.raises(YituoAuthError):
        build_yituo_browser_links(_device(origin="https://evil.example"))
    with pytest.raises(YituoAuthError):
        build_yituo_browser_links(_device(), invite_url="https://evil.example/sign-up?aff=TEAM42")
    with pytest.raises(YituoAuthError):
        build_yituo_browser_links(_device(), invite_url="https://www.yituohub.si/sign-up?aff=")


def test_sign_in_pending_slow_down_then_success():
    calls: list[str] = []
    sleeps: list[float] = []
    now = [0.0]

    def fake_sleep(s: float) -> None:
        sleeps.append(s)
        now[0] += s

    token_responses = [
        httpx.Response(200, json={"success": False, "error": "authorization_pending", "interval": 5}),
        httpx.Response(200, json={"success": False, "error": "slow_down", "interval": 10}),
        httpx.Response(
            200,
            json={
                "success": True,
                "message": "",
                "data": {
                    "api_key": "sk-yituo-test-key-12345678",
                    "base_url": YITUO_BASE_URL,
                    "group": "default",
                    "app_id": YITUO_APP_ID,
                    "user": {"id": 42, "username": "alice", "display_name": "Alice"},
                },
            },
        ),
    ]

    def handler(request: httpx.Request) -> httpx.Response:
        calls.append(request.url.path)
        if request.url.path == "/api/app-auth/device":
            return httpx.Response(
                200,
                json={
                    "success": True,
                    "message": "",
                    "data": {
                        "device_code": "secret-dc",
                        "user_code": "GLCX-LPWX",
                        "verification_uri": f"{YITUO_ORIGIN}/app-authorize",
                        "verification_uri_complete": f"{YITUO_ORIGIN}/app-authorize?code=GLCX-LPWX",
                        "expires_in": 600,
                        "interval": 5,
                    },
                },
            )
        assert request.url.path == "/api/app-auth/token"
        body = json.loads(request.content)
        assert body == {"device_code": "secret-dc"}
        return token_responses.pop(0)

    opened: list[str] = []
    shown: list[str] = []
    grant = sign_in_with_yituo(
        open_url=opened.append,
        show_code=lambda code, _links: shown.append(code),
        transport=httpx.MockTransport(handler),
        clock=lambda: now[0],
        sleep_fn=fake_sleep,
    )

    assert shown == ["GLCX-LPWX"]
    assert opened == ["https://www.yituohub.si/sign-in?redirect=%2Fapp-authorize%3Fcode%3DGLCX-LPWX"]
    # 首次轮询前也等待，收到 slow_down 后改用 10s
    assert sleeps == [5.0, 5.0, 10.0]
    assert calls.count("/api/app-auth/device") == 1
    assert grant.api_key == "sk-yituo-test-key-12345678"
    assert grant.user.display_name == "Alice"


@pytest.mark.parametrize(
    "err_code",
    ["access_denied", "expired_token", "invalid_grant", "token_limit", "token_disabled", "unknown_code"],
)
def test_sign_in_stops_on_terminal_errors(err_code: str):
    device_calls = 0

    def handler(request: httpx.Request) -> httpx.Response:
        nonlocal device_calls
        if request.url.path == "/api/app-auth/device":
            device_calls += 1
            return httpx.Response(
                200,
                json={
                    "success": True,
                    "data": {
                        "device_code": "secret-dc",
                        "user_code": "ABCD-2345",
                        "verification_uri": f"{YITUO_ORIGIN}/app-authorize",
                        "verification_uri_complete": f"{YITUO_ORIGIN}/app-authorize?code=ABCD-2345",
                        "expires_in": 600,
                        "interval": 5,
                    },
                },
            )
        return httpx.Response(200, json={"success": False, "error": err_code, "message": "failed"})

    with pytest.raises(YituoAuthError) as exc_info:
        sign_in_with_yituo(
            open_url=lambda _: None,
            show_code=lambda _c, _l: None,
            transport=httpx.MockTransport(handler),
            sleep_fn=lambda _: None,
        )
    assert exc_info.value.code == err_code
    assert "secret-dc" not in str(exc_info.value)
    assert device_calls == 1


def test_sign_in_stops_after_three_consecutive_network_failures():
    token_attempts = 0

    def handler(request: httpx.Request) -> httpx.Response:
        nonlocal token_attempts
        if request.url.path == "/api/app-auth/device":
            return httpx.Response(
                200,
                json={
                    "success": True,
                    "data": {
                        "device_code": "secret-dc",
                        "user_code": "ABCD-2345",
                        "verification_uri": f"{YITUO_ORIGIN}/app-authorize",
                        "verification_uri_complete": f"{YITUO_ORIGIN}/app-authorize?code=ABCD-2345",
                        "expires_in": 600,
                        "interval": 5,
                    },
                },
            )
        token_attempts += 1
        raise httpx.ConnectError("offline")

    with pytest.raises(YituoAuthError) as exc_info:
        sign_in_with_yituo(
            open_url=lambda _: None,
            show_code=lambda _c, _l: None,
            transport=httpx.MockTransport(handler),
            sleep_fn=lambda _: None,
        )
    assert exc_info.value.code == "network_error"
    assert token_attempts == 3


def test_sign_in_respects_http_429_and_rejects_foreign_base_url():
    def handler_429(request: httpx.Request) -> httpx.Response:
        if request.url.path == "/api/app-auth/device":
            return httpx.Response(429, headers={"Retry-After": "120"}, text="Too Many Requests")
        raise AssertionError("should not poll")

    with pytest.raises(YituoAuthError) as exc_info:
        sign_in_with_yituo(
            open_url=lambda _: None,
            show_code=lambda _c, _l: None,
            transport=httpx.MockTransport(handler_429),
            sleep_fn=lambda _: None,
        )
    assert exc_info.value.code == "rate_limited"
    assert exc_info.value.retry_after == 120.0

    def handler_bad_base(request: httpx.Request) -> httpx.Response:
        if request.url.path == "/api/app-auth/device":
            return httpx.Response(
                200,
                json={
                    "success": True,
                    "data": {
                        "device_code": "secret-dc",
                        "user_code": "ABCD-2345",
                        "verification_uri": f"{YITUO_ORIGIN}/app-authorize",
                        "verification_uri_complete": f"{YITUO_ORIGIN}/app-authorize?code=ABCD-2345",
                        "expires_in": 600,
                        "interval": 5,
                    },
                },
            )
        return httpx.Response(
            200,
            json={
                "success": True,
                "data": {
                    "api_key": "sk-test",
                    "base_url": "https://evil.example/v1",
                    "group": "default",
                    "app_id": YITUO_APP_ID,
                    "user": {"id": 1, "username": "alice", "display_name": "Alice"},
                },
            },
        )

    with pytest.raises(YituoAuthError) as exc_info:
        sign_in_with_yituo(
            open_url=lambda _: None,
            show_code=lambda _c, _l: None,
            transport=httpx.MockTransport(handler_bad_base),
            sleep_fn=lambda _: None,
        )
    assert exc_info.value.code == "invalid_response"


def test_sign_in_cancels_cleanly():
    cancel = threading.Event()
    cancel.set()

    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(
            200,
            json={
                "success": True,
                "data": {
                    "device_code": "secret-dc",
                    "user_code": "ABCD-2345",
                    "verification_uri": f"{YITUO_ORIGIN}/app-authorize",
                    "verification_uri_complete": f"{YITUO_ORIGIN}/app-authorize?code=ABCD-2345",
                    "expires_in": 600,
                    "interval": 5,
                },
            },
        )

    with pytest.raises(YituoAuthError) as exc_info:
        sign_in_with_yituo(
            open_url=lambda _: None,
            show_code=lambda _c, _l: None,
            cancel_event=cancel,
            transport=httpx.MockTransport(handler),
        )
    assert exc_info.value.code == "cancelled"
