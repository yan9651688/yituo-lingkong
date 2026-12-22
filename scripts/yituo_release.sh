#!/bin/sh
# 构建「易拓·灵控」macOS Apple Silicon 发行产物：
# 1. 调用上游 scripts/build_dmg.sh --check 打出内置精简 CPython brain 的应用包并通过泄漏/自启动检查；
# 2. 封装卷标为「易拓·灵控」、内含「易拓·灵控.app」与 Applications 快捷方式的同源命名包 YituoLingkong-<version>-mac-arm64.dmg；
# 3. 挂载最终 DMG，验证「易拓·灵控.app」签名合法、无本机路径泄漏，并在屏蔽外部 Python 环境下执行 --self-test 干跑；
# 4. 生成 SHA256SUMS 与官网 /downloads/yituo-ai/lingkong/latest.json；
# 5. 如提供了 YITUO_UPDATE_SIGNING_KEY（Ed25519 私钥路径，绝不入库），生成 freefall-update.json 与 .sig。
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK="${FREEFALL_DMG_WORK:-$ROOT/build/dmg}"
DIST="$ROOT/dist"
PY="$ROOT/.venv/bin/python"
[ -x "$PY" ] || PY="$(command -v python3)"

VERSION="$("$PY" -c 'import tomllib, pathlib; print(tomllib.loads(pathlib.Path("pyproject.toml").read_text())["project"]["version"])')"
TAG="v${VERSION}"
APP_BUNDLE_NAME="易拓·灵控.app"
DMG_NAME="YituoLingkong-${VERSION}-mac-arm64.dmg"

echo "==> 构建并验证易拓·灵控 ${VERSION} (macOS arm64)"
"$ROOT/scripts/build_dmg.sh" --check

STAGE_APP="$WORK/stage/Freefall.app"
[ -d "$STAGE_APP" ] || { echo "error: missing $STAGE_APP" >&2; exit 1; }

DMG_ROOT="$WORK/lingkong-dmgroot"
rm -rf "$DMG_ROOT" "$DIST/$DMG_NAME"
mkdir -p "$DMG_ROOT"
ditto "$STAGE_APP" "$DMG_ROOT/$APP_BUNDLE_NAME"
ln -s /Applications "$DMG_ROOT/Applications"
hdiutil create -quiet -volname "易拓·灵控" -srcfolder "$DMG_ROOT" -fs APFS -format ULMO -ov "$DIST/$DMG_NAME"
rm -rf "$DMG_ROOT"
if [ -n "${FREEFALL_SIGN_ID:-}" ]; then
  codesign --force --timestamp --sign "$FREEFALL_SIGN_ID" "$DIST/$DMG_NAME"
fi
hdiutil verify -quiet "$DIST/$DMG_NAME"

# 真机挂载验证最终 YituoLingkong DMG 中的「易拓·灵控.app」
MNT="$WORK/lingkong-mnt"
CHECK_OUT="$(mktemp -d "$WORK/check/lingkong.XXXXXX")"
mkdir -p "$MNT"
hdiutil detach -quiet "$MNT" 2>/dev/null || true
hdiutil attach -quiet -nobrowse -readonly -noautoopen -mountpoint "$MNT" "$DIST/$DMG_NAME"
trap 'hdiutil detach -quiet "$MNT" 2>/dev/null || hdiutil detach -quiet -force "$MNT" 2>/dev/null || true' EXIT INT TERM

MOUNTED_APP="$MNT/$APP_BUNDLE_NAME"
[ -d "$MOUNTED_APP" ] || { echo "FAIL: DMG 内缺少 $APP_BUNDLE_NAME" >&2; exit 1; }
[ ! -e "$MNT/Freefall.app" ] || { echo "FAIL: DMG 内残留 Freefall.app" >&2; exit 1; }
codesign --verify --strict --deep "$MOUNTED_APP" || { echo "FAIL: $APP_BUNDLE_NAME 签名校验失败" >&2; exit 1; }
echo "==> 挂载验证: $MOUNTED_APP 存在且签名严格通过"
ls -la "$MNT"

env -i HOME="$HOME" USER="${USER:-}" LOGNAME="${LOGNAME:-}" PATH=/bin:/sbin \
  "$MOUNTED_APP/Contents/MacOS/Freefall" --self-test "$CHECK_OUT" >"$CHECK_OUT/self-test.out" 2>"$CHECK_OUT/self-test.err" || true
[ -f "$CHECK_OUT/result.json" ] || { cat "$CHECK_OUT/self-test.err" >&2; echo "FAIL: self-test 无输出" >&2; exit 1; }
OK="$(plutil -extract ok raw -o - "$CHECK_OUT/result.json" 2>/dev/null || echo "")"
BUNDLED="$(plutil -extract brain_bundled raw -o - "$CHECK_OUT/result.json" 2>/dev/null || echo "")"
DEMO="$(plutil -extract demo raw -o - "$CHECK_OUT/result.json" 2>/dev/null || echo "")"
echo "==> 易拓·灵控.app 离线自检: ok=$OK bundled=$BUNDLED demo=$DEMO out=$CHECK_OUT"
[ "$OK" = "true" ] && [ "$BUNDLED" = "true" ] && [ "$DEMO" = "done" ] || { echo "FAIL: 离线自检未通过" >&2; exit 1; }

hdiutil detach -quiet "$MNT"
trap - EXIT INT TERM

SHA256="$(shasum -a 256 "$DIST/$DMG_NAME" | awk '{print $1}')"
SIZE="$(stat -f%z "$DIST/$DMG_NAME")"
PUBLISHED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

cat > "$DIST/SHA256SUMS" <<EOF
${SHA256}  ${DMG_NAME}
EOF

"$PY" - <<PY
import json, pathlib
dist = pathlib.Path("$DIST")
latest = {
    "version": "$VERSION",
    "published_at": "$PUBLISHED_AT",
    "notes": "易拓·灵控 ${VERSION}：支持直接注册登录易拓账号、默认使用 gpt-codex 分组 GPT 看屏模型、下线第三方模型商、精简中文设置与全量简体中文体验",
    "mac": {
        "url": "/downloads/yituo-ai/lingkong/${DMG_NAME}",
        "dmg": "/downloads/yituo-ai/lingkong/${DMG_NAME}",
        "size": int("$SIZE"),
        "dmg_size": int("$SIZE"),
        "sha256": "$SHA256",
    },
}
(dist / "latest.json").write_text(json.dumps(latest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
print("wrote:", dist / "latest.json")
PY

if [ -n "${YITUO_UPDATE_SIGNING_KEY:-}" ] && [ -f "$YITUO_UPDATE_SIGNING_KEY" ]; then
  echo "==> 使用独立 Ed25519 私钥签发 freefall-update.json.sig"
  "$PY" - <<PY
import base64, json, pathlib
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

dist = pathlib.Path("$DIST")
manifest = {
    "schema": 1,
    "version": "$VERSION",
    "tag": "$TAG",
    "published": "$PUBLISHED_AT",
    "notes_url": "https://github.com/yan9651688/yituo-lingkong/releases/tag/$TAG",
    "assets": {
        "macos-arm64": {
            "name": "$DMG_NAME",
            "sha256": "$SHA256",
            "size": int("$SIZE"),
            "team_id": "${YITUO_APPLE_TEAM_ID:-}",
        }
    },
}
raw = (json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode("utf-8")
(dist / "freefall-update.json").write_bytes(raw)
key_bytes = base64.b64decode(pathlib.Path("$YITUO_UPDATE_SIGNING_KEY").read_text().strip())
sig = Ed25519PrivateKey.from_private_bytes(key_bytes).sign(raw)
(dist / "freefall-update.json.sig").write_text(base64.b64encode(sig).decode("ascii") + "\n", encoding="ascii")
print("signed:", dist / "freefall-update.json.sig")
PY
else
  echo "note: 未设置 YITUO_UPDATE_SIGNING_KEY，已跳过 Ed25519 更新清单签名（发布上线前请使用离线私钥签发）。"
fi

echo "==> 发行产物就绪："
ls -lh "$DIST/$DMG_NAME" "$DIST/latest.json" "$DIST/SHA256SUMS"
