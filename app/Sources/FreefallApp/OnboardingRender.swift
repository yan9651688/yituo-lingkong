import AppKit
import FreefallClient
import FreefallCore
import SwiftUI

/// `FreefallApp --render-onboarding DIR`：使用 SwiftUI ImageRenderer 无头渲染全部核心页面（引导、主面板、精简设置页）为 2x PNG。
@MainActor
enum OnboardingRender {
    struct Shot {
        let name: String
        let step: OnboardingStep
        var guide: GuidePhase = .idle
        var grants: [Bool]? = [true, false, false]
        var speech: SpeechInstall = OnboardingRender.speech()
        var keyCheck: KeyCheckPhase = .idle
        var manualOpen: Bool?
        var setup: (AppState) -> Void = { _ in }
    }

    nonisolated static func step(named n: String) -> OnboardingStep {
        switch n {
        case "share": return .share
        case "permissions": return .permissions
        case "voice": return .voice
        case "modes", "try", "practice": return .practice
        default: return .agent
        }
    }

    static func accounts(_ signedIn: [AgentCLI]) -> [AgentCLI: AgentAccount] {
        Dictionary(uniqueKeysWithValues: AgentCLI.allCases.map { ($0, signedIn.contains($0) ? .signedIn : .missing) })
    }

    nonisolated static func speech(ready: [String] = [], downloading: String? = nil, progress: Double = 0) -> SpeechInstall {
        var s = SpeechInstall()
        for m in LocalSpeechModel.all { s.status(line: "\(m.id) \(ready.contains(m.id) ? "ready" : "missing")") }
        if let downloading, s.begin(downloading) { s.install(line: "progress \(progress)") }
        return s
    }

    static let shots: [Shot] = [
        Shot(name: "1-agent", step: .agent),
        Shot(name: "1-share", step: .share),
        Shot(name: "1-share-private", step: .share) { s in s.captureMode = .app; s.privateApp = "Safari" },
        Shot(name: "2-permissions", step: .permissions),
        Shot(name: "2-permissions-all", step: .permissions, grants: [true, true, true]),
        Shot(name: "3-voice", step: .voice),
        Shot(name: "4-practice", step: .practice),
        Shot(name: "4-practice-done", step: .practice, guide: .done),
    ]

    static func reset(_ s: AppState) {
        s.keyIsSaved = { _ in false }
        s.provider = YituoConfig.providerName
        s.model = YituoConfig.defaultModel
        s.chatgptSignIn = .missing
        s.agentAccounts = accounts([])
        s.speechModel = ""
        s.captureMode = .screen
        s.privateApp = ""
        s.mode = .background
        s.voiceOn = false
        s.voiceEngine = .system
        s.voiceLocal = false
        s.voiceLanguage = "zh"
        s.confirmRisky = true
        s.demo = .idle
        s.consent = Disclosure.Consent(accepted: Set(s.recipients(includeLive: false)))
    }

    private static func saveView<V: View>(_ view: V, scheme: ColorScheme, app: NSApplication, to file: URL) -> Bool {
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        app.appearance = appearance
        let r = ImageRenderer(content: view.environment(\.onboardingStatic, true).environment(\.colorScheme, scheme))
        r.scale = 2
        var image: CGImage?
        (appearance ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance { image = r.cgImage }
        guard let image, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
              (try? png.write(to: file)) != nil else {
            print("failed \(file.path)")
            return false
        }
        print(file.path)
        return true
    }

    static func run(to dir: String) -> Bool {
        KeychainStore.service = "ai.yituo.lingkong.render"
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        guard let store = UserDefaults(suiteName: suite) else { return false }
        store.removePersistentDomain(forName: suite)
        AppState.store = store
        HistoryStore.enabled = false
        defer { store.removePersistentDomain(forName: suite) }
        let state = AppState.shared
        var ok = true
        for shot in shots {
            for scheme in [ColorScheme.light, .dark] {
                reset(state)
                shot.setup(state)
                let view = OnboardingView(state: state, flow: .walked(to: shot.step), guide: shot.guide,
                                          previewGrants: shot.grants, speechPreview: shot.speech,
                                          keyCheck: shot.keyCheck, manualOpen: shot.manualOpen)
                let file = out.appendingPathComponent("\(shot.name)-\(scheme == .dark ? "dark" : "light").png")
                if !saveView(view, scheme: scheme, app: app, to: file) { ok = false }
            }
        }
        // 额外输出主指令面板（浅色）以便直接目视检查中文主面板
        reset(state)
        state.status = .connected
        let popView = PopoverView(state: state).background(P.surface)
        if !saveView(popView, scheme: .light, app: app, to: out.appendingPathComponent("popover-light.png")) { ok = false }
        return ok
    }

    static let suite = "ai.yituo.lingkong.onboarding-render"
}
