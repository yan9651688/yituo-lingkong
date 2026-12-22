"""易拓 AI 直接注册/登录与 gpt-codex 令牌领取客户端。

流程：
1. 登录：POST /api/user/login（支持可选 2FA：POST /api/user/login/verify）；
2. 注册：滑块验证（GET /api/user/slider-challenge -> POST /api/user/slider-verify）+ POST /api/user/register -> 自动登录；
3. 领取用户 gpt-codex 分组 GPT 令牌：POST /api/codex/setup-code -> POST /api/codex/setup；
4. 领取完成后立刻注销临时会话（POST /api/user/auth/logout），仅保留 gpt-codex API 密钥。
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any

import httpx

from .yituo_ext import (
    YITUO_APP_ID,
    YITUO_BASE_URL,
    YITUO_DEFAULT_MODEL,
    YITUO_GROUP,
    YITUO_ORIGIN,
    is_allowed_yituo_url,
)

DEFAULT_TIMEOUT_S = 15.0


class YituoAuthError(RuntimeError):
    """易拓登录/注册过程中的安全异常（绝不包含密码、access_token 或 api_key）。"""

    def __init__(self, code: str, message: str, retry_after: float | None = None):
        super().__init__(message)
        self.code = code
        self.retry_after = retry_after


@dataclass(frozen=True)
class YituoUser:
    id: int
    username: str
    display_name: str


@dataclass(frozen=True)
class YituoGrant:
    api_key: str
    base_url: str
    group: str
    recommended_model: str
    app_id: str
    user: YituoUser


@dataclass(frozen=True)
class YituoTwoFAChallenge:
    flow_token: str
    expires_at: int


@dataclass(frozen=True)
class YituoLoginOutcome:
    grant: YituoGrant | None = None
    two_fa: YituoTwoFAChallenge | None = None


@dataclass(frozen=True)
class YituoSliderChallenge:
    challenge_id: str
    width: int
    height: int
    piece_width: int
    piece_height: int
    piece_y: int
    background_image: str
    piece_image: str
    expires_at: int


def _parse_json_response(resp: httpx.Response) -> dict[str, Any]:
    if resp.status_code == 429:
        ra_raw = resp.headers.get("retry-after")
        retry_after: float | None = None
        if ra_raw:
            try:
                retry_after = max(0.0, float(ra_raw))
            except ValueError:
                retry_after = None
        raise YituoAuthError("rate_limited", "请求过于频繁，请稍后再试。", retry_after=retry_after)
    try:
        data = resp.json()
    except ValueError as exc:
        if resp.status_code < 200 or resp.status_code >= 300:
            raise YituoAuthError("http_error", f"易拓服务返回异常状态（HTTP {resp.status_code}）。") from exc
        raise YituoAuthError("invalid_response", "易拓服务返回了非 JSON 响应。") from exc
    if not isinstance(data, dict):
        raise YituoAuthError("invalid_response", "易拓服务响应格式异常。")
    if resp.status_code < 200 or resp.status_code >= 300:
        msg = str(data.get("message") or f"易拓服务返回异常状态（HTTP {resp.status_code}）。").strip()
        raise YituoAuthError("http_error", msg)
    return data


def _redeem_codex_gpt_grant(
    client: httpx.Client,
    *,
    origin: str,
    expected_base_url: str,
    access_token: str,
    user: YituoUser,
) -> YituoGrant:
    """使用刚登录成功的临时会话领取用户 gpt-codex 分组 GPT 令牌，并随后注销会话。"""
    headers = {
        "Authorization": f"Bearer {access_token}",
        "New-Api-User": str(user.id),
        "Origin": origin,
        "Accept": "application/json",
        "Accept-Language": "zh-CN",
    }
    try:
        r_code = client.post(f"{origin}/api/codex/setup-code", headers=headers)
        code_payload = _parse_json_response(r_code)
        if not code_payload.get("success"):
            msg = str(code_payload.get("message") or "无法获取 GPT 令牌配置码").strip()
            raise YituoAuthError("setup_failed", msg)
        code = str((code_payload.get("data") or {}).get("code") or "").strip()
        if not code:
            raise YituoAuthError("invalid_response", "配置码响应不完整。")

        r_setup = client.post(
            f"{origin}/api/codex/setup",
            json={"code": code},
            headers={"Content-Type": "application/json", "Accept": "application/json", "Accept-Language": "zh-CN"},
        )
        setup_payload = _parse_json_response(r_setup)
        if not setup_payload.get("success"):
            msg = str(setup_payload.get("message") or "无法领取 gpt-codex 令牌").strip()
            raise YituoAuthError("setup_failed", msg)
        sdata = setup_payload.get("data")
        if not isinstance(sdata, dict):
            raise YituoAuthError("invalid_response", "令牌响应缺少数据字段。")
        api_key = str(sdata.get("api_key") or "").strip()
        base_url = str(sdata.get("base_url") or "").strip().rstrip("/")
        model = str(sdata.get("model") or YITUO_DEFAULT_MODEL).strip() or YITUO_DEFAULT_MODEL
        if not api_key or base_url != expected_base_url.rstrip("/"):
            raise YituoAuthError("invalid_response", "返回的接口地址或密钥校验失败。")
        return YituoGrant(
            api_key=api_key,
            base_url=base_url,
            group=YITUO_GROUP,
            recommended_model=model,
            app_id=YITUO_APP_ID,
            user=user,
        )
    finally:
        try:
            client.post(f"{origin}/api/user/auth/logout", headers=headers)
        except Exception:
            pass


def _parse_login_payload(
    client: httpx.Client,
    payload: dict[str, Any],
    *,
    origin: str,
    expected_base_url: str,
) -> YituoLoginOutcome:
    if not payload.get("success"):
        msg = str(payload.get("message") or "用户名或密码错误").strip()
        raise YituoAuthError("login_failed", msg)
    data = payload.get("data")
    if not isinstance(data, dict):
        raise YituoAuthError("invalid_response", "登录响应格式异常。")
    if data.get("require_verification") is True or (data.get("flow_token") and not data.get("access_token")):
        flow_token = str(data.get("flow_token") or "").strip()
        expires_at = int(data.get("expires_at") or 0)
        if not flow_token:
            raise YituoAuthError("invalid_response", "二步验证会话无效。")
        return YituoLoginOutcome(two_fa=YituoTwoFAChallenge(flow_token=flow_token, expires_at=expires_at))

    access_token = str(data.get("access_token") or "").strip()
    user_raw = data.get("user")
    if not access_token or not isinstance(user_raw, dict):
        raise YituoAuthError("invalid_response", "登录结果缺少令牌或用户信息。")
    user_id = user_raw.get("id")
    username = str(user_raw.get("username") or "").strip()
    display_name = str(user_raw.get("display_name") or username).strip() or username
    if not isinstance(user_id, int) or not username:
        raise YituoAuthError("invalid_response", "登录结果用户信息不完整。")

    grant = _redeem_codex_gpt_grant(
        client,
        origin=origin,
        expected_base_url=expected_base_url,
        access_token=access_token,
        user=YituoUser(id=user_id, username=username, display_name=display_name),
    )
    return YituoLoginOutcome(grant=grant)


def login_with_password(
    username: str,
    password: str,
    *,
    origin: str = YITUO_ORIGIN,
    expected_base_url: str = YITUO_BASE_URL,
    timeout: float = DEFAULT_TIMEOUT_S,
    transport: httpx.BaseTransport | None = None,
) -> YituoLoginOutcome:
    """使用易拓用户名和密码直接登录，并领取用户的 gpt-codex 分组 GPT 令牌。"""
    clean_origin = origin.rstrip("/")
    if not is_allowed_yituo_url(clean_origin):
        raise YituoAuthError("invalid_origin", "仅允许连接官方易拓地址。")
    if not username.strip() or not password:
        raise YituoAuthError("invalid_params", "请输入用户名和密码。")

    try:
        with httpx.Client(timeout=httpx.Timeout(timeout), follow_redirects=False, transport=transport) as client:
            resp = client.post(
                f"{clean_origin}/api/user/login",
                json={"username": username.strip(), "password": password},
                headers={"Content-Type": "application/json", "Accept": "application/json", "Accept-Language": "zh-CN"},
            )
            payload = _parse_json_response(resp)
            return _parse_login_payload(client, payload, origin=clean_origin, expected_base_url=expected_base_url)
    except YituoAuthError:
        raise
    except httpx.HTTPError as exc:
        raise YituoAuthError("network_error", "无法连接易拓服务器，请检查网络后重试。") from exc


def verify_login_two_fa(
    flow_token: str,
    code: str,
    *,
    origin: str = YITUO_ORIGIN,
    expected_base_url: str = YITUO_BASE_URL,
    timeout: float = DEFAULT_TIMEOUT_S,
    transport: httpx.BaseTransport | None = None,
) -> YituoGrant:
    """完成二步验证并领取 gpt-codex 令牌。"""
    clean_origin = origin.rstrip("/")
    if not is_allowed_yituo_url(clean_origin):
        raise YituoAuthError("invalid_origin", "仅允许连接官方易拓地址。")
    if not flow_token.strip() or not code.strip():
        raise YituoAuthError("invalid_params", "请输入验证码。")

    try:
        with httpx.Client(timeout=httpx.Timeout(timeout), follow_redirects=False, transport=transport) as client:
            resp = client.post(
                f"{clean_origin}/api/user/login/verify",
                json={"flow_token": flow_token.strip(), "method": "2fa", "code": code.strip()},
                headers={"Content-Type": "application/json", "Accept": "application/json", "Accept-Language": "zh-CN"},
            )
            payload = _parse_json_response(resp)
            outcome = _parse_login_payload(client, payload, origin=clean_origin, expected_base_url=expected_base_url)
            if outcome.grant is None:
                raise YituoAuthError("invalid_response", "验证码校验未完成。")
            return outcome.grant
    except YituoAuthError:
        raise
    except httpx.HTTPError as exc:
        raise YituoAuthError("network_error", "无法连接易拓服务器，请检查网络后重试。") from exc


def register_and_login(
    username: str,
    password: str,
    *,
    slider_token: str = "",
    aff_code: str = "",
    origin: str = YITUO_ORIGIN,
    expected_base_url: str = YITUO_BASE_URL,
    timeout: float = DEFAULT_TIMEOUT_S,
    transport: httpx.BaseTransport | None = None,
) -> YituoGrant:
    """直接注册易拓账号，注册成功后自动登录并领取 gpt-codex 令牌。"""
    clean_origin = origin.rstrip("/")
    if not is_allowed_yituo_url(clean_origin):
        raise YituoAuthError("invalid_origin", "仅允许连接官方易拓地址。")
    if not username.strip() or not password:
        raise YituoAuthError("invalid_params", "请输入用户名和密码。")

    headers = {"Content-Type": "application/json", "Accept": "application/json", "Accept-Language": "zh-CN"}
    if slider_token.strip():
        headers["X-Slider-Token"] = slider_token.strip()
    body: dict[str, str] = {"username": username.strip(), "password": password}
    if aff_code.strip():
        body["aff_code"] = aff_code.strip()

    try:
        with httpx.Client(timeout=httpx.Timeout(timeout), follow_redirects=False, transport=transport) as client:
            resp = client.post(f"{clean_origin}/api/user/register", json=body, headers=headers)
            payload = _parse_json_response(resp)
            if not payload.get("success"):
                msg = str(payload.get("message") or "注册失败，请检查输入信息").strip()
                raise YituoAuthError("register_failed", msg)
    except YituoAuthError:
        raise
    except httpx.HTTPError as exc:
        raise YituoAuthError("network_error", "无法连接易拓服务器，请检查网络后重试。") from exc

    outcome = login_with_password(
        username,
        password,
        origin=clean_origin,
        expected_base_url=expected_base_url,
        timeout=timeout,
        transport=transport,
    )
    if outcome.grant is None:
        raise YituoAuthError("invalid_response", "注册成功但自动登录失败，请手动登录。")
    return outcome.grant
