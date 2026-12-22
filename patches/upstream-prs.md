# 易拓·灵控 补丁面与上游 PR 同步台账

本仓库为 `walidboulanouar/freefall` 的长期可同步下游发行版（`origin`: `yan9651688/yituo-lingkong`，`upstream`: `walidboulanouar/freefall`）。

## 1. 补丁面隔离原则（低冲突红线）

- **易拓业务逻辑全部写入独立文件**，严禁散落进上游高频热点文件（`server/session.py`、`brain/loop.py`、`safety/gate.py`、`ClientSession.swift`、`Executor.swift`）。
- **上游 Python 注册表文件采用 EOF 钩子挂载**，不在字典正文内部插行，确保跨大版本 `git merge upstream/main` 冲突最小化。

### 独立新增模块（0 上游交集）
- `src/freefall/yituo_ext.py` — 易拓常量、EOF 注册钩子、模型目录与协议推断、STT 构造
- `src/freefall/yituo_auth.py` — RFC 8628 设备授权客户端
- `src/freefall/providers/yituo.py` — 易拓多协议聚合适配器（Anthropic / Gemini / Codex Responses / OpenAI Chat）
- `app/Sources/FreefallCore/YituoAuth.swift` — Swift 直接注册/登录、2FA、拼图滑块校验、gpt-codex 令牌领取与纯 GPT 视觉模型筛选
- `app/Sources/FreefallApp/YituoAccountSection.swift` — 易拓账号直接登录/注册、原生 SwiftUI 滑块验证与 GPT 模型选择组件
- `app/Sources/FreefallApp/YituoLocalization.swift` — 易拓·灵控独立简体中文文案与动态提示翻译层（保持 FreefallCore 原生单测零破坏）
- `tests/test_yituo_auth.py`、`tests/test_yituo_provider.py`、`app/Tests/FreefallCoreTests/YituoAuthTests.swift` — 易拓专属离线单测
- `.github/workflows/upstream-sync.yml`、`scripts/yituo_release.sh`、`patches/upstream-prs.md`

### 上游薄挂载点清单（同步上游时仅需重点核对以下位置）
| 文件 | 改动方式 | 目的 |
|---|---|---|
| `src/freefall/config.py` | 文件末尾 2 行 EOF 钩子 | 注册 `yituo` 密钥环境变量与默认地址 |
| `src/freefall/providers/__init__.py` | 文件末尾 2 行 EOF 钩子 | 注册 `yituo` provider |
| `src/freefall/cli.py` | `APP_ID = "ai.yituo.lingkong"` + 末尾 2 行 EOF 钩子 | 隔离钥匙串服务名与 CLI vendor 映射 |
| `src/freefall/audio/stt.py` | `make_stt` 末尾 3 行分支 | 支持 `yituo` 语音路由（默认本机离线识别接管） |
| `src/freefall/update.py` | 修改 `FEED_REPO` 与 `GITHUB_HOSTS` | 指向 `yan9651688/yituo-lingkong` 与易拓同源域名，防止更新覆盖回官方原版 |
| `app/Sources/FreefallCore/BrainLaunch.swift` | `providers` 末尾追加 `Yituo`（默认 `gpt-6.1-sol`）+ `brainKeyAccounts` 隔离分支 | 仅在易拓模式下传递 `YITUO_API_KEY`，避免误触发 OpenAI Decisions |
| `app/Sources/FreefallCore/ModelChoice.swift` | `firstWorking` / `mayImprove` 各 1 行 | 已登录易拓时优先自动启用易拓 |
| `app/Sources/FreefallCore/Disclosure.swift` | `company(vendor:)` 1 行 | 菜单栏与首次知情同意明确显示发往 `Yituo AI` |
| `app/Sources/FreefallCore/KeyCheck.swift` | `route(_:)` 1 行 | 支持校验 `Yituo` 密钥 |
| `app/Sources/FreefallCore/UpdateInstall.swift` | 优先查找 `易拓·灵控.app` 回退 `Freefall.app` | 支持自更新安装中文包名 `.app` |
| `app/Sources/FreefallClient/KeychainWrite.swift` | 默认 `service = "ai.yituo.lingkong"` | 与原版 `ai.freefall.app` 钥匙串完全隔离 |
| `app/Sources/FreefallClient/Speech.swift` | `OpenAISpeech` 支持可配 `endpoint` | 消除硬编码地址 |
| `app/Sources/FreefallClient/UI/BuddyViews.swift` | 悬浮状态胶囊与确认条按钮文案中文化 | 屏幕悬浮条与安全确认条显示简体中文 |
| `app/Sources/FreefallApp/*.swift` | 纯易拓单一供应商收口、5 栏精简设置页、全量简体中文 UI | 下线第三方模型商与工程配置，统一品牌与中文体验 |
| `app/Resources/Freefall-Info.plist` + `AppIcon.icns` + `*.lproj` + `app/scripts/bundle.sh` | 独立 `CFBundleIdentifier`、蓝紫声波星芒图标与中文包名 | 独立 Bundle ID `ai.yituo.lingkong`，DMG 与桌面显示蓝紫图标与 `易拓·灵控.app` |

## 2. 上游未合入外部 PR 临时补丁台账

上游维护者在合入外部 PR 前通常会重写移植并重新提交到 `main`。因此：
- **默认策略**：不提前合入上游未合并的外部 PR，统一由每日 `upstream-sync.yml` 跟随 `upstream/main`。
- **紧急例外**：若确需提前引入某个上游 PR，须使用独立 commit、登记下表，并在上游正式合入后立刻 `git revert` 对应临时 commit。

| 上游 PR # | 摘要 | 本仓库临时 Commit | 引入日期 | 状态 / 撤回记录 |
|---|---|---|---|---|
| （当前为空） | — | — | — | — |
