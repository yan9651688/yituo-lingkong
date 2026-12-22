import Foundation
import FreefallClient
import FreefallCore
import Testing
@testable import FreefallApp

@MainActor
private func freshState(suite: String = "ai.yituo.lingkong.first-model-tests") -> (AppState, UserDefaults) {
    KeychainStore.service = "ai.yituo.lingkong.first-model-tests"
    AppState.keyPresence.clear()
    let store = UserDefaults(suiteName: suite)!
    store.removePersistentDomain(forName: suite)
    let s = AppState(store: store)
    s.keyIsSaved = { _ in false }
    s.applyBrainSettings = {}
    return (s, store)
}

@MainActor @Test func aFreshInstallAlwaysStartsOnYituoGPTCodex() {
    let (s, store) = freshState()
    #expect(s.provider == YituoConfig.providerName)
    #expect(s.model == YituoConfig.defaultModel)
    #expect(s.providerSpec == "yituo:\(YituoConfig.defaultModel)")
    #expect(!s.model.lowercased().contains("claude"))
    #expect(s.voiceLanguage == "zh")
    #expect(s.brainArguments.contains("--stt"))
    #expect(s.brainArguments.contains("off"))
    #expect(store.string(forKey: "provider") == YituoConfig.providerName)
    #expect(store.string(forKey: "model") == YituoConfig.defaultModel)
}

@MainActor @Test func pickFirstModelNeverSwitchesToThirdPartyProviders() {
    let (s, _) = freshState(suite: "ai.yituo.lingkong.first-model-no-scan")
    s.keyIsSaved = { $0 == "OPENROUTER_API_KEY" || $0 == "OPENAI_API_KEY" }
    s.chatgptSignIn = .chatgpt
    var finished = false
    s.pickFirstModel { finished = true }
    #expect(finished)
    #expect(s.provider == YituoConfig.providerName)
    #expect(s.model == YituoConfig.defaultModel)
}

@MainActor @Test func storedClaudeModelIsRejectedAndReplacedWithDefaultGPT() {
    let suite = "ai.yituo.lingkong.first-model-no-claude"
    let store = UserDefaults(suiteName: suite)!
    store.removePersistentDomain(forName: suite)
    store.set(YituoConfig.providerName, forKey: "provider")
    store.set("claude-sonnet-4-5", forKey: "model")
    let s = AppState(store: store)
    #expect(s.provider == YituoConfig.providerName)
    #expect(s.model == YituoConfig.defaultModel)
    #expect(!s.model.lowercased().contains("claude"))
}

@MainActor @Test func yituoModeNeverExposesOpenAIAsRecipient() {
    let (s, _) = freshState(suite: "ai.yituo.lingkong.first-model-recipients")
    let recipients = s.recipients(includeLive: false)
    #expect(recipients == ["Yituo AI"])
    #expect(!recipients.contains("OpenAI"))
    #expect(s.disclosureText.contains("易拓 AI"))
    #expect(!s.disclosureText.contains("Freefall"))
}
