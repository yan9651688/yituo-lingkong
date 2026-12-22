import Foundation
import FreefallClient
import FreefallCore

/// 易拓·灵控独立简体中文文案与展示映射层（0 上游文件交集，保持 FreefallCore 原生单测完整）。
enum YituoCopy {
    /// 状态标签中文映射（菜单栏、主面板、悬浮胶囊）。
    static func label(_ label: AgentLabel) -> String {
        switch label {
        case .idle: return "就绪"
        case .listening: return "聆听中"
        case .thinking: return "思考中"
        case .working: return "执行中"
        case .paused: return "已暂停"
        case .waiting: return "等待确认"
        }
    }

    static func rawLabel(_ raw: String) -> String {
        switch raw {
        case "Ready": return "就绪"
        case "Idle", "": return "空闲"
        case "Listening": return "聆听中"
        case "Thinking": return "思考中"
        case "Working": return "执行中"
        case "Paused": return "已暂停"
        case "Waiting for you": return "等待确认"
        default: return localize(raw)
        }
    }

    /// 操作模式中文标题与精简说明。
    static func modeTitle(_ mode: InputMode) -> String {
        switch mode {
        case .dryRun: return "演练"
        case .background: return "后台"
        case .drive: return "接管"
        case .guide: return "引导"
        }
    }

    static func modeNote(_ mode: InputMode) -> String {
        switch mode {
        case .dryRun: return "仅展示计划，不执行点击或输入。"
        case .background: return "后台协助操作应用，不抢占鼠标指针。"
        case .drive: return "使用真实键鼠操作，移动鼠标即接管。"
        case .guide: return "标注并指引位置，由你亲自点击。"
        }
    }

    /// 指针容差中文标题与说明。
    static func toleranceTitle(_ t: PointerTolerance) -> String {
        switch t {
        case .sensitive: return "灵敏"
        case .standard: return "标准"
        case .assistive: return "辅助防误触"
        }
    }

    static func toleranceNote(_ t: PointerTolerance) -> String {
        switch t {
        case .sensitive: return "轻微移动鼠标即暂停执行。"
        case .standard: return "明显移动鼠标时暂停执行。"
        case .assistive: return "需持续移动较大距离才暂停，减少抖动误停。"
        }
    }

    /// 引导顶部步骤胶囊中文名。
    static func tabName(_ tab: OnboardingTab) -> String {
        switch tab {
        case .agent: return "账号"
        case .permissions: return "权限"
        case .voice: return "语音"
        }
    }

    static func stepName(_ step: OnboardingStep) -> String {
        switch step {
        case .agent: return "账号登录"
        case .share: return "数据说明"
        case .permissions: return "系统权限"
        case .voice: return "语音设置"
        case .practice: return "快速上手"
        }
    }

    /// 语音识别语言中文选项（代码与后端 Whisper / Apple Speech 对齐）。
    static let voiceLanguages: [(code: String, name: String)] = [
        ("zh", "中文"),
        ("", "自动识别"),
        ("en", "英语"),
        ("ja", "日语"),
        ("ko", "韩语"),
        ("fr", "法语"),
        ("de", "德语"),
        ("es", "西班牙语"),
    ]

    /// 本机离线语音模型中文说明。
    static func speechModelNote(_ id: String) -> String {
        switch id {
        case "parakeet:v3": return "识别快、多语种均衡（推荐）"
        case "canary:180m-flash": return "轻量快速，适合欧美语种"
        case "whisper:small": return "中文与多语种通用，体积小"
        case "whisper:turbo": return "高精度多语种识别，占用较大"
        default: return "本机离线语音识别"
        }
    }

    /// 知情同意中文正文（仅涉及易拓 AI，不再列举其他第三方厂商）。
    static func disclosureText(memoryOn: Bool) -> String {
        let base = "运行时，易拓·灵控会将当前屏幕画面与所操作应用的界面文本发送至易拓 AI（GPT 模型）用于规划操作；语音识别默认在本机完成，不上传录音。"
        return memoryOn
            ? base + " 开启任务记忆后，最近任务摘要也会随请求发送，数据仅保存在本机。"
            : base
    }

    static let privateModeHint = "隐私模式仅共享所选单个应用的窗口，其余区域全部遮黑。"
    static let onDeviceSpeechHint = "语音指令默认使用本机离线识别，无需上传录音。"
    static let memoryLocalNote = "任务与偏好仅保存在本机，随时可清空。"
    static let diagnosticContents = "包含版本、系统信息、权限状态与脱敏运行日志，绝不包含密码或 API 密钥。"

    /// 菜单栏与面板顶部共享状态文案。
    static func sendingText(capture: CaptureMode, targetApp: String?, active: Bool) -> String {
        let scope = capture == .app ? (targetApp.map { "仅「\($0)」" } ?? "隐私模式") : "全屏"
        if !active {
            return "\(scope) · 待命中（易拓 AI）"
        }
        return "\(scope) → 易拓 AI"
    }

    static func menuBarTitle(capture: CaptureMode, targetApp: String?, active: Bool) -> String {
        guard active else { return "" }
        return capture == .app ? (targetApp ?? "单应用") : "运行中"
    }

    /// 将来自 FreefallCore / Python 引擎的英文状态、错误与提示转为简洁简体中文。
    static func localize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let exact: [String: String] = [
            "Ready": "就绪",
            "Idle": "空闲",
            "Not connected": "未连接",
            "Connecting": "连接中",
            "Not reachable": "无法连接",
            "Listening": "聆听中",
            "Thinking": "思考中",
            "Working": "执行中",
            "Paused": "已暂停",
            "Waiting for you": "等待确认",
            "Starting the brain": "正在启动本地引擎…",
            "Microphone unavailable": "麦克风不可用",
            "Check Screen Recording permission": "请检查屏幕录制权限",
            "Choose an app to share": "请先选择要共享的应用",
            "Show the shared app's window": "请先显示所共享应用的窗口",
            "Screen capture failed. Try reconnecting.": "屏幕采集失败，请重试连接。",
            "No speech heard": "未检测到语音",
            "Back online": "已重新连接",
            "Lost the brain. Reconnecting": "本地引擎断开，正在重连",
            "Can't reach the brain": "无法连接本地引擎",
            "Took too long, so I stopped": "耗时过长，已自动停止",
            "Stuck on the same step, so I stopped": "重复卡在同一操作，已停止",
            "Ran out of steps before finishing": "已达最大步数上限",
            "Done, but I could not confirm it": "已执行，但未能确认结果",
            "That command did not run": "该指令未能执行",
            "Insert did not run": "文本插入未能执行",
            "Another agent is acting": "已有其他任务正在执行",
            "I could not hear that": "未能识别这段语音",
            "Screen capture stopped": "屏幕采集已停止",
            "That did not work": "执行未成功，请重试",
            "The model refused the key": "登录凭据已失效，请重新登录",
            "The model is busy or out of quota": "当前模型繁忙或额度不足",
            "The model took too long": "模型响应超时，请重试",
            "Could not reach the model": "无法连接易拓模型服务",
            "The download stopped. Try again.": "下载中断，请重试。",
            "No microphone input": "未检测到麦克风输入",
            "Copied": "已复制",
            "Could not copy": "复制失败",
            "Report copied": "诊断报告已复制",
            "Inserted": "已输入到当前应用",
            "Inserting": "正在输入…",
            "Nothing to insert": "暂无可输入的内容",
            "Not connected to the brain.": "本地引擎尚未连接。",
            "Dry run: planned, nothing typed": "演练模式：已规划，未实际输入",
            "Up to date": "已是最新版本",
            "Approve Freefall in System Settings > General > Login Items.": "请在「系统设置 → 通用 → 登录项」中允许易拓·灵控。",
            "Available once Freefall runs as an app from its bundle.": "将易拓·灵控移入「应用程序」运行后即可开启自启。",
            "Could not turn on launch at login.": "无法开启登录自启，请稍后重试。",
            "Could not turn off launch at login.": "无法关闭登录自启，请稍后重试。",
        ]
        if let mapped = exact[trimmed] { return mapped }

        let lower = trimmed.lowercased()
        if lower.contains("401") || lower.contains("unauthorized") || lower.contains("invalid api key") || lower.contains("refused the key") {
            return "易拓登录已失效，请在「设置 → 账号与模型」中重新登录。"
        }
        if lower.contains("429") || lower.contains("quota") || lower.contains("rate limit") {
            return "当前账户额度不足或请求频繁，请稍后重试。"
        }
        if lower.contains("no key") || lower.contains("needs a key") || lower.contains("missing_key") {
            return "请先登录易拓账号。"
        }
        if lower.contains("timed out") || lower.contains("timeout") || lower.contains("took too long") {
            return "请求超时，请检查网络或切换其他 GPT 模型后重试。"
        }
        if lower.contains("built-in brain is damaged") {
            return "内置运行引擎已损坏，请重新下载安装易拓·灵控。"
        }
        if lower.contains("already in use") || lower.contains("is taken by another program") {
            return "本地服务端口被占用，请重启易拓·灵控后再试。"
        }
        if lower.contains("could not find its brain") {
            return "未找到内置运行引擎，请重新下载安装易拓·灵控。"
        }
        if lower.contains("already used by another app") || lower.contains("macOS uses") || lower.contains("conflicts") {
            return "该快捷键与系统或其他应用冲突，请换一个组合键。"
        }
        if lower.contains("input source") || lower.contains("moved") {
            return "系统已占用 ⌃Space，已自动切换语音快捷键，可在「设置 → 快捷键」调整。"
        }
        if lower.contains("apple's on-device speech") {
            return "当前正使用 macOS 本机离线语音识别。"
        }
        if lower.contains("accessibility") && lower.contains("re-enable") {
            return "应用更新后若辅助功能未生效，请在系统设置中关闭再重新开启易拓·灵控。"
        }
        if lower.contains("screen recording") {
            return "请在「系统设置 → 隐私与安全性 → 屏幕录制」中允许易拓·灵控。"
        }
        if lower.contains("accessibility") {
            return "请在「系统设置 → 隐私与安全性 → 辅助功能」中允许易拓·灵控。"
        }
        if lower.contains("microphone") {
            return "请在「系统设置 → 隐私与安全性 → 麦克风」中允许易拓·灵控。"
        }
        if lower.contains("wait for") && lower.contains("task") {
            return "当前有任务正在执行，请等任务完成后再安装更新。"
        }
        if lower.contains("signature") || lower.contains("checksum") || lower.contains("sha-256") {
            return "安装包校验未通过，已取消安装。"
        }
        if lower.contains("could not reach") || lower.contains("offline") || lower.contains("network") {
            return "网络连接失败，请检查网络后重试。"
        }

        return trimmed
            .replacingOccurrences(of: "Freefall.app", with: "\(YituoConfig.appName).app")
            .replacingOccurrences(of: "Freefall", with: YituoConfig.appName)
    }

    /// 格式化耗时为简洁中文。
    static func duration(_ s: Double) -> String {
        if s < 10 { return String(format: "%.1f 秒", s) }
        if s < 60 { return String(format: "%.0f 秒", s) }
        if s < 3600 { return String(format: "%.0f 分钟", s / 60) }
        return String(format: "%.0f 小时", s / 3600)
    }

    /// 格式化相对时间为简洁中文。
    static func ago(_ d: Date) -> String {
        let s = max(0, Date().timeIntervalSince(d))
        if s < 60 { return "刚刚" }
        if s < 3600 { return "\(max(1, Int(s / 60))) 分钟前" }
        if s < 86400 { return "\(Int(s / 3600)) 小时前" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M/d"
        return f.string(from: d)
    }
}
