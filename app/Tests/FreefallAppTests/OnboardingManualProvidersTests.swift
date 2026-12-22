import FreefallCore
import Testing
@testable import FreefallApp

/// 易拓·灵控已下线所有第三方模型供应商，引导页与设置页仅保留易拓 AI（gpt-codex）。
@MainActor
@Test func onboardingOnlyExposesYituoProvider() {
    #expect(OnboardingView.manualProviders.count == 1)
    #expect(OnboardingView.manualProviders.first?.value == YituoConfig.providerName)
    #expect(OnboardingView.manualProviders.first?.title == "易拓 AI")
}

@MainActor
@Test func settingsPanesAreSimplifiedAndLocalized() {
    let titles = SettingsView.Pane.allCases.map(\.rawValue)
    #expect(titles == ["账号与模型", "常规", "语音", "安全与隐私", "快捷键与关于"])
    #expect(titles.allSatisfy { !$0.contains("Freefall") && !$0.contains("OpenAI") && !$0.contains("Claude") })
}
