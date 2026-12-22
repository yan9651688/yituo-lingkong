import AppKit
import FreefallClient
import FreefallCore
import SwiftUI
import Testing
@testable import FreefallApp

// MARK: - 对比度（WCAG 2.1 AA）

@Test func onboardingTextMeetsAAContrastInLightAndDark() {
    #expect(abs(OB.contrast(0x000000, 0xFFFFFF) - 21) < 0.01)
    for p in OB.textPairs {
        let light = OB.contrast(p.text.light, p.on.light)
        let dark = OB.contrast(p.text.dark, p.on.dark)
        #expect(light >= 4.5, "\(p.name), light: \(light)")
        #expect(dark >= 4.5, "\(p.name), dark: \(dark)")
    }
}

@Test func heroTextAndControlsStandOut() {
    for stop in OB.skyLight { #expect(OB.contrast(OB.heroInkHex.light, stop) >= 4.5) }
    for stop in OB.skyDark { #expect(OB.contrast(OB.heroInkHex.dark, stop) >= 4.5) }
    #expect(OB.contrast(OB.actionHex.light, OB.surfaceHex.light) >= 3)
    #expect(OB.contrast(OB.actionHex.dark, OB.surfaceHex.dark) >= 3)
    #expect(OB.contrast(OB.okHex.light, OB.cardHex.light) >= 3)
    #expect(OB.contrast(OB.okHex.dark, OB.cardHex.dark) >= 3)
}

@MainActor
func onboardingState() -> AppState {
    KeychainStore.service = "ai.yituo.lingkong.onboarding-tests"
    let suite = "ai.yituo.lingkong.app.onboarding-tests"
    let store = UserDefaults(suiteName: suite)!
    store.removePersistentDomain(forName: suite)
    let s = AppState(store: store)
    s.keyIsSaved = { _ in false }
    s.chatgptSignIn = .missing
    s.agentAccounts = [:]
    s.speechModel = ""
    s.provider = YituoConfig.providerName
    s.model = YituoConfig.defaultModel
    s.captureMode = .screen
    s.voiceOn = true
    s.consent = Disclosure.Consent(accepted: Set(s.recipients(includeLive: false)))
    return s
}

@MainActor
func spoken(_ step: OnboardingStep, _ state: AppState) async -> [OBAccessibilityLog.Entry] {
    try? await Task.sleep(nanoseconds: 2_000_000)
    _ = NSApplication.shared
    OBAccessibilityLog.entries = []
    OBAccessibilityLog.recording = true
    defer { OBAccessibilityLog.recording = false }
    var install = SpeechInstall()
    for m in LocalSpeechModel.all { install.status(line: "\(m.id) missing") }
    let r = ImageRenderer(content: OnboardingView(state: state, flow: .walked(to: step), previewGrants: [true, false, false],
                                                  speechPreview: install)
        .environment(\.onboardingStatic, true))
    r.scale = 0.25
    let image = r.cgImage
    #expect(image != nil, "\(step.name): did not render")
    return OBAccessibilityLog.entries
}

/// 易拓·灵控全简体中文 VoiceOver 门禁 + 禁止出现第三方供应商与 Freefall 字样。
let expectedLabels: [OnboardingStep: [String]] = [
    .agent: ["第 1 / 3 步：账号", "登录易拓账号", "跳过", "继续"],
    .share: ["第 1 / 3 步：账号，数据说明", "数据与隐私说明", "易拓·灵控会将当前屏幕画面",
             "共享范围: 全屏", "共享范围: 隐私模式（单应用）", "上一步", "我知道了"],
    .permissions: ["第 2 / 3 步：权限", "开启系统权限", "辅助功能：", "屏幕录制：", "麦克风：", "上一步", "继续"],
    .voice: ["第 3 / 3 步：语音", "语音控制", "语音识别", "系统本机识别：使用中", "同时语音朗读回复", "试听本机语音", "跳过", "继续"],
    .practice: ["三步已完成，快速上手（可选）", "快速体验", "播放演示", "默认模式: 后台执行", "默认模式: 仅引导标注",
                "连按两次 Esc", "登录系统时自动启动", "记住最近任务与偏好", "上一步", "完成"],
]

let forbiddenUIWords = ["Freefall", "OpenRouter", "Anthropic", "Claude", "ChatGPT", "Ollama", "DeepSeek"]

@MainActor
@Test func everyOnboardingScreenIsChineseAndFreeOfThirdPartyProviders() async {
    let state = onboardingState()
    for step in OnboardingStep.allCases {
        let entries = await spoken(step, state)
        let labels = entries.map(\.label)
        #expect(entries.contains { $0.control }, "\(step.name): no controls")
        for want in expectedLabels[step] ?? [] {
            #expect(labels.contains { $0.contains(want) }, "\(step.name): nothing labelled \"\(want)\"")
        }
        for e in entries {
            #expect(!e.label.isEmpty, "\(step.name): an element with no label")
            for bad in forbiddenUIWords {
                #expect(!e.label.contains(bad), "\(step.name): found forbidden word \"\(bad)\" in \"\(e.label)\"")
            }
            if e.control { #expect(!(e.hint ?? "").isEmpty, "\(step.name): \"\(e.label)\" has no hint") }
        }
    }
}

@MainActor
@Test func skipIsNeverOfferedOnTheDisclosureOrPermissions() async {
    let state = onboardingState()
    for step in OnboardingStep.allCases {
        let offersSkip = await spoken(step, state).contains { $0.control && $0.label == "跳过" }
        #expect(offersSkip == OnboardingFlow.walked(to: step).canSkip, "\(step.name)")
        if step == .share || step == .permissions { #expect(!offersSkip, "\(step.name) offers Skip") }
    }
}

@MainActor
@Test func theDisclosureShownIsTheDisclosureTextWordForWord() async {
    let state = onboardingState()
    let entries = await spoken(.share, state)
    #expect(entries.contains { $0.label == state.disclosureText })
}
