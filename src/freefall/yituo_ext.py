"""易拓 AI（Yituo）独立扩展层：常量、EOF 挂载注册、纯 GPT（gpt-codex）模型目录与协议判定。

所有易拓专属逻辑集中在独立模块中，避免深度侵入上游高频热点文件。
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Any
from urllib.parse import urlsplit

import httpx

YITUO_ORIGIN = "https://www.yituohub.si"
YITUO_BASE_URL = f"{YITUO_ORIGIN}/v1"
YITUO_GEMINI_BASE_URL = f"{YITUO_ORIGIN}/v1beta"
YITUO_APP_ID = "yituo-lingkong"
YITUO_APP_NAME = "易拓·灵控"
YITUO_KEY_ENV = "YITUO_API_KEY"
YITUO_BUNDLE_ID = "ai.yituo.lingkong"
YITUO_FEED_REPO = "yan9651688/yituo-lingkong"
YITUO_DOWNLOAD_HOST = "www.yituohub.si"
YITUO_GROUP = "gpt-codex"
YITUO_DEFAULT_MODEL = "gpt-6.1-sol"

# 严禁使用的非 GPT / Claude 模型关键词
_FORBIDDEN_MODEL_RE = re.compile(r"(?:^|[/:-])(?:claude|anthropic)(?:$|[-_.:0-9])", re.I)

# 不适合桌面看屏操控的模型（生图、音频、向量、评审、纯推理等）
_NON_VISION_RE = re.compile(
    r"(?:^|[/:-])(?:"
    r"gpt-image|dall-e|imagen|flux|midjourney|mj_|suno|veo|kling|sora|jimeng|hailuo|vidu|wan\d|"
    r"whisper|tts|audio|transcribe|speech|"
    r"text-embedding|embedding|embed|bge-|rerank|moderation|"
    r"codex-auto-review|"
    r"deepseek-reasoner|deepseek-r1|deepseek-v4-pro"
    r")(?:$|[-_.:0-9])",
    re.I,
)

# 仅允许 gpt-codex 分组下的 GPT 视觉模型
_GPT_VISION_RE = re.compile(
    r"^(?:openai/)?(?:gpt-4o|gpt-4\.1|gpt-4\.5|gpt-5|gpt-6|chatgpt-4o)",
    re.I,
)

_NORM1000_EXTRA_RE = re.compile(r"(?:^|/)(?:deepseek-flash)", re.I)


class YituoAuthExpiredError(RuntimeError):
    """易拓 API 密钥失效（HTTP 401），需清理本地凭据并提示重新登录。"""


@dataclass(frozen=True)
class YituoModelInfo:
    """易拓 /v1/models 返回项解析后的模型描述。"""

    id: str
    owned_by: str
    protocol: str  # "openai-responses" | "openai-chat"
    supports_vision: bool
    coordinate_space: str  # "pixels" | "norm1000"
    supported_endpoints: tuple[str, ...] = ()


def is_forbidden_yituo_model(model_id: str, owned_by: str = "") -> bool:
    """易拓·灵控仅使用 gpt-codex 分组下的 GPT 模型，彻底禁止 Claude / Anthropic。"""
    lower = model_id.strip().lower()
    owner = owned_by.strip().lower()
    if owner in ("anthropic", "claude"):
        return True
    return bool(_FORBIDDEN_MODEL_RE.search(lower))


def is_allowed_yituo_url(url: str) -> bool:
    """仅允许官方易拓域名 https://www.yituohub.si，或本地测试回环地址。"""
    try:
        parts = urlsplit(url)
    except ValueError:
        return False
    if parts.username is not None or parts.password is not None:
        return False
    host = (parts.hostname or "").lower().rstrip(".")
    if parts.scheme == "https" and host == YITUO_DOWNLOAD_HOST:
        return True
    if parts.scheme in ("http", "https") and host in ("127.0.0.1", "localhost", "::1"):
        return True
    return False


def normalize_yituo_origin(base_url: str) -> str:
    """将 https://www.yituohub.si/v1 或 /v1beta 归一化为站点根地址。"""
    cleaned = (base_url or YITUO_BASE_URL).strip().rstrip("/")
    for suffix in ("/v1beta", "/v1"):
        if cleaned.endswith(suffix):
            return cleaned[: -len(suffix)]
    return cleaned


def infer_yituo_protocol(
    model_id: str,
    owned_by: str = "",
    supported_endpoints: tuple[str, ...] | list[str] = (),
) -> str:
    """推断易拓 gpt-codex 渠道最优协议（GPT-5 / GPT-6 / Codex 统一走 /v1/responses）。"""
    lower = model_id.strip().lower()
    owner = owned_by.strip().lower()
    endpoints = {str(e).strip().lower() for e in supported_endpoints if e}

    if is_forbidden_yituo_model(lower, owner):
        raise ValueError("易拓·灵控仅使用 GPT 模型（gpt-codex 分组），不支持 Claude 模型")

    if (
        "codex" in lower
        or owner == "codex"
        or "openai-response" in endpoints
        or re.match(r"^(?:openai/)?gpt-(?:5|6)(?:$|[.-])", lower)
    ):
        return "openai-responses"

    return "openai-chat"


def infer_coordinate_space(model_id: str) -> str:
    """决定模型点击坐标系（GPT 系列统一使用 pixels）。"""
    from .commands import NORM1000, model_space

    if _NORM1000_EXTRA_RE.search(model_id.strip()):
        return NORM1000
    return model_space(model_id)


def infer_yituo_model(raw: dict[str, Any]) -> YituoModelInfo | None:
    """解析易拓 /v1/models 中的单条模型记录，严格过滤非 GPT 与不可看屏模型。"""
    model_id = str(raw.get("id") or "").strip()
    if not model_id:
        return None
    owned_by = str(raw.get("owned_by") or "").strip()
    if is_forbidden_yituo_model(model_id, owned_by):
        return None

    raw_eps = raw.get("supported_endpoint_types")
    endpoints = tuple(str(e) for e in raw_eps if isinstance(e, str)) if isinstance(raw_eps, list) else ()

    if _NON_VISION_RE.search(model_id):
        supports_vision = False
    else:
        supports_vision = bool(_GPT_VISION_RE.search(model_id))

    protocol = infer_yituo_protocol(model_id, owned_by, endpoints)
    return YituoModelInfo(
        id=model_id,
        owned_by=owned_by,
        protocol=protocol,
        supports_vision=supports_vision,
        coordinate_space=infer_coordinate_space(model_id),
        supported_endpoints=endpoints,
    )


def _model_rank(item: YituoModelInfo, preferred_model: str = YITUO_DEFAULT_MODEL) -> tuple[int, str]:
    """优先排列实测延迟低且看屏命中率高的 gpt-codex GPT 模型。"""
    lower = item.id.lower()
    pref = preferred_model.strip().lower()
    if pref and lower == pref:
        return (0, lower)
    if lower == "gpt-6.1-sol":
        return (1, lower)
    if lower == "gpt-6-sol":
        return (2, lower)
    if lower.startswith("gpt-6.") and any(tag in lower for tag in ("sol", "terra", "luna")):
        return (3, lower)
    if lower.startswith("gpt-6"):
        return (4, lower)
    if lower.startswith("gpt-5.6-"):
        return (5, lower)
    if lower.startswith("gpt-5"):
        return (6, lower)
    return (7, lower)


def fetch_yituo_models(
    api_key: str,
    *,
    base_url: str = YITUO_BASE_URL,
    preferred_model: str = YITUO_DEFAULT_MODEL,
    vision_only: bool = True,
    timeout: float = 15.0,
    transport: httpx.BaseTransport | None = None,
) -> list[YituoModelInfo]:
    """调用易拓 GET /v1/models 获取当前 gpt-codex 令牌下可用的 GPT 看屏模型列表。"""
    if not api_key or not api_key.strip():
        raise ValueError("缺少易拓 API 密钥")
    if not is_allowed_yituo_url(base_url):
        raise ValueError("易拓接口地址校验失败，拒绝发送密钥到非授权域名")

    origin = normalize_yituo_origin(base_url)
    url = f"{origin}/v1/models"
    with httpx.Client(
        timeout=httpx.Timeout(timeout),
        follow_redirects=False,
        transport=transport,
    ) as client:
        resp = client.get(
            url,
            headers={
                "Authorization": f"Bearer {api_key.strip()}",
                "Accept": "application/json",
            },
        )
    if resp.status_code == 401:
        raise YituoAuthExpiredError("易拓登录已失效，请重新登录")
    if resp.status_code >= 400:
        raise RuntimeError(f"获取易拓模型列表失败（HTTP {resp.status_code}）")
    try:
        payload = resp.json()
    except ValueError as exc:
        raise RuntimeError("易拓模型列表返回了无法解析的 JSON") from exc

    rows = payload.get("data") if isinstance(payload, dict) else None
    if not isinstance(rows, list):
        raise RuntimeError("易拓模型列表响应结构异常")

    seen: set[str] = set()
    models: list[YituoModelInfo] = []
    for row in rows:
        if not isinstance(row, dict):
            continue
        info = infer_yituo_model(row)
        if info is None or info.id in seen:
            continue
        if vision_only and not info.supports_vision:
            continue
        seen.add(info.id)
        models.append(info)

    models.sort(key=lambda item: _model_rank(item, preferred_model=preferred_model))
    return models


def make_yituo_stt(model: str, config: Any):
    """gpt-codex 分组不含云端 Whisper 模型，默认交由本机离线语音识别（Apple / 本地模型）接管。"""
    from .audio.stt import OffSTT, OpenAITranscription

    chosen = (model or "").strip().lower()
    if chosen in ("", "auto", "off", "local"):
        return OffSTT()
    api_key = config.api_key("yituo")
    base_url = config.base_url("yituo") or YITUO_BASE_URL
    if not is_allowed_yituo_url(base_url):
        raise ValueError("易拓语音接口地址校验失败")
    origin = normalize_yituo_origin(base_url)
    language = getattr(config, "stt_language", "")
    return OpenAITranscription(chosen, api_key, f"{origin}/v1", vendor="yituo", language=language)


# ------------------------------------------------------------------ EOF 挂载钩子
def register_config(key_envs: dict[str, list[str]], base_urls: dict[str, str]) -> None:
    """在 config.py 末尾注册易拓默认密钥变量和地址，避免改动上游字典正文引发合并冲突。"""
    key_envs.setdefault("yituo", [YITUO_KEY_ENV])
    base_urls.setdefault("yituo", YITUO_BASE_URL)


def register_vendors(vendors: dict[str, str]) -> None:
    """在 providers/__init__.py 末尾注册易拓 vendor。"""
    vendors.setdefault("yituo", "yituo")


def register_cli_maps(key_env_for: dict[str, str], app_providers: dict[str, str]) -> None:
    """在 cli.py 末尾注册易拓 CLI 映射。"""
    key_env_for.setdefault("yituo", YITUO_KEY_ENV)
    app_providers.setdefault("yituo", "yituo")
    app_providers.setdefault("易拓", "yituo")
    app_providers.setdefault("易拓 ai", "yituo")
