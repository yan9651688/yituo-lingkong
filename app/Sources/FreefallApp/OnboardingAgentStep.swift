import FreefallClient
import FreefallCore
import SwiftUI

/// Where a pasted key is: kept as a lightweight type alias for OnboardingView init compatibility.
enum KeyCheckPhase: Equatable {
    case idle, checking
    case done(KeyCheck.Verdict)
}

/// 引导第 1 步：仅保留易拓账号直接登录/注册与 gpt-codex GPT 模型选择，下线所有第三方供应商与 CLI 扫描。
extension OnboardingView {
    static let manualProviders: [(value: String, title: String)] = [
        (YituoConfig.providerName, "易拓 AI"),
    ]

    var chosen: BrainLaunch.Provider { BrainLaunch.provider(named: YituoConfig.providerName) }
    var hasKey: Bool { state.yituoAccount.isSignedIn || state.keyIsSaved(YituoConfig.keyAccount) }

    static let demoLine = "演练模式仅在本机预览步骤，不会实际点击或输入。"

    @ViewBuilder var agentStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            YituoAccountSection(state: state, compact: true)
        }
    }
}
