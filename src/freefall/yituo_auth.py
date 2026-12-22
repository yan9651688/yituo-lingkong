"""易拓 AI OAuth 2.0 设备授权（RFC 8628）客户端。

严格遵循 YITUO_APP_AUTH_AGENT.md（RFC 8628 设备授权）：
- 固定请求站点 https://www.yituohub.si，不跟随重定向，单次超时 15 秒；
- device_code 仅保留在内存，永不写入日志、URL、错误消息或磁盘；
- 首次轮询前先等待 interval 秒；严格串行轮询；正确响应 slow_down；
- 连续 3 次网络错误停止；遇到业务终态、取消或本地总超时立刻停止；
- 绝不在失败/过期后自动循环重试 /device。
"""

from __future__ import annotations

import threading
import time
from dataclasses import dataclass
from typing import Any, Callable
from urllib.parse import parse_qs, urlencode, urlsplit

import httpx

from .yituo_ext import YITUO_APP_ID, YITUO_APP_NAME, YITUO_BASE_URL, YITUO_ORIGIN

DEFAULT_TIMEOUT_S = 15.0
MIN_POLL_INTERVAL_S = 5
MAX_CONSECUTIVE_NETWORK_FAILURES = 3

# 终态错误码及安全中文提示
_TERMINAL_MESSAGES: dict[str, str] = {
    "access_denied": "你拒绝了授权，或当前账号不可用。",
    "expired_token": "授权已过期，请重新登录。",
    "invalid_grant": "授权无效或已领取，请重新登录。",
    "token_limit": "账号令牌数量已达上限，请前往易拓官网删除不用的令牌后重试。",
    "token_disabled": "此应用令牌已被安全停用，请前往易拓官网检查。",
}


class YituoAuthError(RuntimeError):
    """易拓设备授权过程中的安全异常（不包含 device_code 或 api_key）。"""

    def __init__(self, code: str, message: str, retry_after: float | None = None):
        super().__init__(message)
        self.code = code
        self.retry_after = retry_after


@dataclass(frozen=True)
class DeviceAuthStart:
    device_code: str
    user_code: str
    verification_uri: str
    verification_uri_complete: str
    expires_in: int
    interval: int


@dataclass(frozen=True)
class BrowserLinks:
    login: str
    register: str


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
    app_id: str
    user: YituoUser


def _validate_origin(url: str, expected_origin: str) -> tuple[str, str, str]:
    """校验 URL 严格匹配预期 origin 且不含账号密码/锚点。"""
    parts = urlsplit(url)
    expected = urlsplit(expected_origin)
    if (
        parts.scheme != expected.scheme
        or parts.netloc != expected.netloc
        or parts.username is not None
        or parts.password is not None
        or parts.fragment
    ):
        raise YituoAuthError("invalid_response", "授权地址域名校验失败")
    return parts.scheme, parts.netloc, parts.path


def build_yituo_browser_links(
    device: DeviceAuthStart,
    invite_url: str = "",
    *,
    origin: str = YITUO_ORIGIN,
) -> BrowserLinks:
    """按易拓接入规范构造带顶层 aff 与单次编码 redirect 的登录/注册链接。"""
    _, _, consent_path = _validate_origin(device.verification_uri_complete, origin)
    consent_qs = parse_qs(urlsplit(device.verification_uri_complete).query, keep_blank_values=True)
    codes = consent_qs.get("code", [])
    if consent_path != "/app-authorize" or not device.user_code or len(codes) != 1 or codes[0] != device.user_code:
        raise YituoAuthError("invalid_response", "授权地址校验失败")

    aff = ""
    if invite_url:
        _, _, invite_path = _validate_origin(invite_url, origin)
        invite_qs = parse_qs(urlsplit(invite_url).query, keep_blank_values=True)
        affs = invite_qs.get("aff", [])
        if invite_path != "/sign-up" or len(affs) != 1 or not affs[0].strip():
            raise YituoAuthError("invalid_invite", "请使用易拓账号中复制的完整邀请链接")
        aff = affs[0].strip()

    redirect_target = f"/app-authorize?{urlencode({'code': device.user_code})}"

    def _entry(path: str) -> str:
        params: list[tuple[str, str]] = []
        if aff:
            params.append(("aff", aff))
        params.append(("redirect", redirect_target))
        return f"{origin.rstrip('/')}{path}?{urlencode(params)}"

    return BrowserLinks(login=_entry("/sign-in"), register=_entry("/sign-up"))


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
    if resp.status_code == 404:
        raise YituoAuthError("not_found", "易拓应用授权接口暂不可用（HTTP 404）。")
    if resp.status_code < 200 or resp.status_code >= 300:
        raise YituoAuthError("http_error", f"易拓服务返回异常状态（HTTP {resp.status_code}）。")
    try:
        data = resp.json()
    except ValueError as exc:
        raise YituoAuthError("invalid_response", "易拓服务返回了非 JSON 响应。") from exc
    if not isinstance(data, dict):
        raise YituoAuthError("invalid_response", "易拓服务响应格式异常。")
    return data


def start_device_auth(
    *,
    app_id: str = YITUO_APP_ID,
    app_name: str = YITUO_APP_NAME,
    group: str = "",
    origin: str = YITUO_ORIGIN,
    timeout: float = DEFAULT_TIMEOUT_S,
    transport: httpx.BaseTransport | None = None,
) -> DeviceAuthStart:
    """调用 POST /api/app-auth/device 发起单次授权请求。"""
    url = f"{origin.rstrip('/')}/api/app-auth/device"
    try:
        with httpx.Client(timeout=httpx.Timeout(timeout), follow_redirects=False, transport=transport) as client:
            resp = client.post(
                url,
                json={"app_id": app_id, "app_name": app_name, "group": group},
                headers={"Content-Type": "application/json", "Accept": "application/json"},
            )
    except httpx.HTTPError as exc:
        raise YituoAuthError("network_error", "无法连接易拓服务器，请检查网络后重试。") from exc

    payload = _parse_json_response(resp)
    if not payload.get("success"):
        msg = str(payload.get("message") or "无法发起易拓授权登录")
        raise YituoAuthError("device_failed", msg)

    data = payload.get("data")
    if not isinstance(data, dict):
        raise YituoAuthError("invalid_response", "授权响应缺少数据字段")

    device_code = str(data.get("device_code") or "").strip()
    user_code = str(data.get("user_code") or "").strip()
    verification_uri = str(data.get("verification_uri") or "").strip()
    verification_uri_complete = str(data.get("verification_uri_complete") or "").strip()
    expires_in = data.get("expires_in")
    interval = data.get("interval")

    if (
        not device_code
        or not user_code
        or not verification_uri
        or not verification_uri_complete
        or not isinstance(expires_in, int)
        or expires_in <= 0
        or not isinstance(interval, int)
        or interval < MIN_POLL_INTERVAL_S
    ):
        raise YituoAuthError("invalid_response", "授权响应字段不完整")

    _validate_origin(verification_uri, origin)
    _validate_origin(verification_uri_complete, origin)

    return DeviceAuthStart(
        device_code=device_code,
        user_code=user_code,
        verification_uri=verification_uri,
        verification_uri_complete=verification_uri_complete,
        expires_in=expires_in,
        interval=max(MIN_POLL_INTERVAL_S, interval),
    )


def _sleep_cancelable(seconds: float, cancel_event: threading.Event | None, sleep_fn: Callable[[float], None]) -> bool:
    """可随时取消的等待；返回 True 表示已被取消。"""
    if cancel_event is None:
        sleep_fn(seconds)
        return False
    return cancel_event.wait(timeout=seconds)


def sign_in_with_yituo(
    *,
    open_url: Callable[[str], None],
    show_code: Callable[[str, BrowserLinks], None],
    app_id: str = YITUO_APP_ID,
    app_name: str = YITUO_APP_NAME,
    group: str = "",
    invite_url: str = "",
    origin: str = YITUO_ORIGIN,
    expected_base_url: str = YITUO_BASE_URL,
    timeout: float = DEFAULT_TIMEOUT_S,
    cancel_event: threading.Event | None = None,
    transport: httpx.BaseTransport | None = None,
    clock: Callable[[], float] = time.monotonic,
    sleep_fn: Callable[[float], None] = time.sleep,
) -> YituoGrant:
    """完整串行执行易拓设备授权流程并返回一次性 API 密钥。"""
    started_at = clock()
    device = start_device_auth(
        app_id=app_id,
        app_name=app_name,
        group=group,
        origin=origin,
        timeout=timeout,
        transport=transport,
    )
    links = build_yituo_browser_links(device, invite_url=invite_url, origin=origin)
    deadline = started_at + float(device.expires_in)
    interval = max(MIN_POLL_INTERVAL_S, device.interval)

    show_code(device.user_code, links)
    open_url(links.login)

    token_url = f"{origin.rstrip('/')}/api/app-auth/token"
    network_failures = 0

    with httpx.Client(timeout=httpx.Timeout(timeout), follow_redirects=False, transport=transport) as client:
        while True:
            remaining = deadline - clock()
            if remaining <= 0:
                raise YituoAuthError("expired_token", _TERMINAL_MESSAGES["expired_token"])
            if cancel_event and cancel_event.is_set():
                raise YituoAuthError("cancelled", "已取消登录。")

            # 首次轮询也必须先等待 interval 秒
            wait_s = min(float(interval), remaining)
            if _sleep_cancelable(wait_s, cancel_event, sleep_fn):
                raise YituoAuthError("cancelled", "已取消登录。")

            remaining = deadline - clock()
            if remaining <= 0:
                raise YituoAuthError("expired_token", _TERMINAL_MESSAGES["expired_token"])
            if cancel_event and cancel_event.is_set():
                raise YituoAuthError("cancelled", "已取消登录。")

            req_timeout = min(timeout, max(1.0, remaining))
            try:
                resp = client.post(
                    token_url,
                    json={"device_code": device.device_code},
                    headers={"Content-Type": "application/json", "Accept": "application/json"},
                    timeout=httpx.Timeout(req_timeout),
                )
                payload = _parse_json_response(resp)
                network_failures = 0
            except httpx.HTTPError as exc:
                if cancel_event and cancel_event.is_set():
                    raise YituoAuthError("cancelled", "已取消登录。") from exc
                network_failures += 1
                if network_failures >= MAX_CONSECUTIVE_NETWORK_FAILURES:
                    raise YituoAuthError("network_error", "连续多次连接易拓失败，请检查网络后重新登录。") from exc
                continue

            if payload.get("success") is True:
                data = payload.get("data")
                if not isinstance(data, dict):
                    raise YituoAuthError("invalid_response", "授权结果缺少凭据数据")
                api_key = str(data.get("api_key") or "").strip()
                base_url = str(data.get("base_url") or "").strip().rstrip("/")
                returned_app_id = str(data.get("app_id") or "").strip()
                user_raw = data.get("user")
                if (
                    not api_key
                    or base_url != expected_base_url.rstrip("/")
                    or returned_app_id != app_id
                    or not isinstance(user_raw, dict)
                ):
                    raise YituoAuthError("invalid_response", "授权结果校验失败")
                username = str(user_raw.get("username") or "").strip()
                display_name = str(user_raw.get("display_name") or username).strip()
                user_id = user_raw.get("id")
                if not isinstance(user_id, int) or not username:
                    raise YituoAuthError("invalid_response", "授权结果缺少账号资料")
                return YituoGrant(
                    api_key=api_key,
                    base_url=base_url,
                    group=str(data.get("group") or ""),
                    app_id=returned_app_id,
                    user=YituoUser(id=user_id, username=username, display_name=display_name),
                )

            err_code = str(payload.get("error") or "unknown").strip()
            if err_code == "authorization_pending":
                srv_interval = payload.get("interval")
                if isinstance(srv_interval, int) and srv_interval >= MIN_POLL_INTERVAL_S:
                    interval = srv_interval
                continue
            if err_code == "slow_down":
                srv_interval = payload.get("interval")
                if isinstance(srv_interval, int) and srv_interval >= MIN_POLL_INTERVAL_S:
                    interval = srv_interval
                else:
                    interval = min(30, interval + 5)
                continue

            message = _TERMINAL_MESSAGES.get(err_code) or str(payload.get("message") or "登录失败，请稍后重试。")
            raise YituoAuthError(err_code, message)
