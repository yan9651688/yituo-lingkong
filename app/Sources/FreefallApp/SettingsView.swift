import FreefallClient
import FreefallCore
import SwiftUI

/// 精简中文设置页：5 个分栏，彻底移除第三方模型商、手动 Key 表单与本地引擎工程地址。
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case account = "账号与模型"
        case general = "常规"
        case voice = "语音"
        case privacy = "安全与隐私"
        case shortcuts = "快捷键与关于"

        var id: String { rawValue }
        var icon: (String, Color) {
            switch self {
            case .account: return ("person.crop.circle.fill", P.sky)
            case .general: return ("gearshape.fill", .gray)
            case .voice: return ("mic.fill", P.canopy)
            case .privacy: return ("shield.fill", P.landed)
            case .shortcuts: return ("command", .gray)
            }
        }
    }

    @ObservedObject var state: AppState
    @ViewState var pane: Pane? = .account
    @StateObject var mic = MicrophonePermission()
    @ViewState var reportNote: String?
    @ViewState var microphoneList: [AudioInputDevice] = []
    @ViewState var launchAtLogin = false
    @ViewState var launchNote: String?
    @ViewState var memoryContents = MemoryStore.Contents()

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $pane) { p in
                Label {
                    Text(p.rawValue).font(T.body)
                } icon: {
                    Image(systemName: p.icon.0).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(RoundedRectangle(cornerRadius: 5).fill(p.icon.1.opacity(0.85)))
                }
                .tag(p)
            }
            .navigationSplitViewColumnWidth(164)
        } detail: {
            Group {
                switch pane ?? .account {
                case .account: accountPane
                case .general: generalPane
                case .voice: voicePane
                case .privacy: privacyPane
                case .shortcuts: shortcutsAndAboutPane
                }
            }
            .formStyle(.grouped)
            .toggleStyle(CanopySwitch())
            .safeAreaInset(edge: .top, spacing: 0) {
                Text((pane ?? .account).rawValue).font(T.title).foregroundStyle(P.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.top, 14)
            }
        }
        .tint(P.canopy)
        .frame(width: 680, height: 500)
    }

    // MARK: - 1. 账号与模型

    var accountPane: some View {
        Form {
            Section {
                YituoAccountSection(state: state, compact: false)
            }
            Section(header: FormHeader("连接状态")) {
                LabeledContent("运行状态") {
                    HStack(spacing: 10) {
                        statusDot
                        if case .unreachable = state.status {
                            Button("重试") { state.connect() }
                        }
                    }
                }
                if let note = state.brainNote, !note.isEmpty {
                    Text(YituoCopy.localize(note)).font(T.callout).foregroundStyle(P.ink2).textSelection(.enabled)
                }
            }
        }
    }

    var statusDot: some View {
        let (text, color): (String, Color) = {
            switch state.status {
            case .connected: return ("已连接", P.landed)
            case .connecting: return ("连接中", P.hold)
            case .unreachable: return ("连接异常", P.cutaway)
            case .off: return ("未连接", P.ink3)
            }
        }()
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(T.caption).foregroundStyle(P.ink2)
        }
    }

    // MARK: - 2. 常规

    var generalPane: some View {
        Form {
            Section(header: FormHeader("操控行为")) {
                LabeledContent("操作模式") {
                    ModeSegments(mode: $state.mode, driveAllowed: state.driveConsent).frame(width: 300)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("执行节奏").accessibilityHidden(true)
                        Spacer()
                        Text("稳妥").font(T.caption).foregroundStyle(P.ink3)
                        Slider(value: $state.speed, in: 0...1, step: 0.5).frame(width: 150)
                            .accessibilityLabel("执行节奏")
                        Text("快速").font(T.caption).foregroundStyle(P.ink3)
                    }
                    Text("稳妥模式会在每一步后等待界面稳定。").font(T.callout).foregroundStyle(P.ink2)
                }
                Toggle("显示悬浮助手", isOn: $state.showBuddy)
                Toggle("空闲时跟随光标", isOn: $state.followCursor)
            }

            Section(header: FormHeader("屏幕标注")) {
                Toggle("允许在屏幕上绘制引导标注", isOn: $state.drawingOn)
                Toggle("让模型识别已绘制的标注", isOn: $state.drawingsVisible)
                Picker("移动速度", selection: $state.cursorSpeed) {
                    Text("慢").tag(Theme.Buddy.Speed.slow)
                    Text("中").tag(Theme.Buddy.Speed.normal)
                    Text("快").tag(Theme.Buddy.Speed.fast)
                }
                .pickerStyle(.segmented)
            }

            Section(header: FormHeader("启动与更新")) {
                Toggle("登录系统时自动启动", isOn: Binding(get: { launchAtLogin }, set: { on in
                    state.loginItem.set(on)
                    launchAtLogin = state.loginItem.isOn
                    launchNote = state.loginItem.note
                }))
                if let launchNote {
                    Text(YituoCopy.localize(launchNote)).font(T.callout).foregroundStyle(P.ink2)
                }
                Toggle("每日自动检查更新", isOn: $state.updateDaily)
                LabeledContent("新手向导") {
                    Button("重新运行引导") { state.runOnboarding() }
                }
            }
            .onAppear {
                launchAtLogin = state.loginItem.isOn
                launchNote = state.loginItem.note
            }
        }
    }

    // MARK: - 3. 语音

    var voicePane: some View {
        Form {
            Section(header: FormHeader("输入与语言")) {
                Picker("麦克风", selection: Binding(get: { state.companion.microphoneUID ?? "" },
                                                  set: { state.companion.microphoneUID = $0.isEmpty ? nil : $0 })) {
                    Text("跟随系统默认").tag("")
                    ForEach(microphoneList) { Text($0.name).tag($0.uid) }
                    if let uid = state.companion.microphoneUID, MicrophoneChoice.resolve(uid: uid, in: microphoneList) == nil {
                        Text("未连接（使用系统默认）").tag(uid)
                    }
                }
                Picker("识别语言", selection: Binding(get: { state.voiceLanguage }, set: { code in
                    state.voiceLanguage = code
                    state.brainSettingsChanged()
                })) {
                    ForEach(YituoCopy.voiceLanguages, id: \.code) { Text($0.name).tag($0.code) }
                }
            }

            SpeechRecognitionSection(state: state)

            Section(header: FormHeader("语音朗读")) {
                Toggle("朗读回答内容", isOn: $state.voiceOn)
                Picker("系统音色", selection: $state.voiceName) {
                    Text("系统默认").tag("")
                    ForEach(SystemSpeech.voices, id: \.id) { v in Text(v.name).tag(v.id) }
                }
                .disabled(!state.voiceOn)
                HStack {
                    Text("语速").accessibilityHidden(true)
                    Spacer()
                    Text("慢").font(T.caption).foregroundStyle(P.ink3)
                    Slider(value: $state.voiceRate, in: 0...1).frame(width: 150)
                        .accessibilityLabel("朗读语速")
                    Text("快").font(T.caption).foregroundStyle(P.ink3)
                }
                .disabled(!state.voiceOn)
                LabeledContent("试听") {
                    Button("播放测试语音") { state.playTestReply("你好，我是\(YituoConfig.appName)。") }
                }
                .disabled(!state.voiceOn)
            }
        }
        .onAppear {
            microphoneList = state.microphones.inputDevices()
            if state.voiceEngine != .system { state.voiceEngine = .system }
        }
    }

    // MARK: - 4. 安全与隐私

    var privacyPane: some View {
        Form {
            Section(header: FormHeader("操作安全")) {
                Toggle("发送、删除、付款或输入密码前先确认", isOn: $state.confirmRisky)
                Stepper(value: $state.countdown, in: 1...10) {
                    HStack {
                        Text("确认倒计时")
                        Spacer()
                        Text("\(state.countdown) 秒").font(T.mono.monospacedDigit()).foregroundStyle(P.ink2)
                    }
                }
                Toggle("允许接管键鼠模式", isOn: $state.driveConsent)
                VStack(alignment: .leading, spacing: 4) {
                    Picker("鼠标打断灵敏度", selection: $state.pointerTolerance) {
                        ForEach(PointerTolerance.allCases, id: \.self) {
                            Text(YituoCopy.toleranceTitle($0)).tag($0)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(YituoCopy.toleranceNote(state.pointerTolerance)).font(T.callout).foregroundStyle(P.ink2)
                }
            }

            Section(header: FormHeader("画面共享")) {
                Picker("共享范围", selection: $state.captureMode) {
                    Text("全屏").tag(CaptureMode.screen)
                    Text("隐私模式（单应用）").tag(CaptureMode.app)
                }
                if state.captureMode == .app {
                    Picker("共享应用", selection: $state.privateApp) {
                        Text("选择应用").tag("")
                        ForEach(Self.appChoices(state.privateApp), id: \.self) { Text($0).tag($0) }
                    }
                }
                Toggle("允许模型看到灵控悬浮窗口", isOn: $state.letModelSeeFreefall)
                Text(state.sendingText).font(T.callout).foregroundStyle(P.ink2)
            }

            Section(header: FormHeader("系统权限")) {
                let granted = state.currentPermissions()
                permissionRow("屏幕录制", granted.screenRecordingWorks) {
                    PermissionsModel.open("Privacy_ScreenCapture")
                }
                permissionRow("辅助功能", granted.accessibility) {
                    PermissionsModel.open("Privacy_Accessibility")
                }
                if let stale = InputReadiness.staleGrantNote(granted) {
                    Text(YituoCopy.localize(stale)).font(T.callout).foregroundStyle(P.ink2)
                }
                permissionRow("麦克风", mic.status == .authorized,
                              button: mic.status == .notDetermined ? "允许" : "打开设置") {
                    Task { await mic.resolve { PermissionsModel.open("Privacy_Microphone") } }
                }
                .disabled(mic.requesting)
                .onAppear { mic.refresh() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    mic.refresh()
                }
            }

            Section(header: FormHeader("任务记忆")) {
                Toggle("记住最近任务与偏好", isOn: $state.companion.memoryEnabled)
                if memoryContents.isEmpty {
                    Text("暂无记忆记录").font(T.callout).foregroundStyle(P.ink3)
                } else {
                    ForEach(memoryContents.preferences) { e in
                        LabeledContent("偏好") { Text(e.text).font(T.callout).lineLimit(2).textSelection(.enabled) }
                    }
                    ForEach(memoryContents.tasks) { e in
                        LabeledContent("任务") { Text(e.text).font(T.callout).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }
                    }
                }
                Button("清空记忆") {
                    state.clearMemory()
                    memoryContents = state.memory.load()
                }
                .disabled(memoryContents.isEmpty)
            }
            .onAppear { memoryContents = state.memory.load() }
        }
    }

    // MARK: - 5. 快捷键与关于

    var shortcutsAndAboutPane: some View {
        Form {
            Section(header: FormHeader("快捷键")) {
                LabeledContent("按住说话") {
                    ShortcutRecorder(current: state.companion.talk, others: [state.companion.stop, state.companion.open],
                                     clearable: false) { s in
                        if let s { state.companion.talk = s }
                    }
                }
                LabeledContent("呼出指令面板") {
                    ShortcutRecorder(current: state.companion.open, others: [state.companion.talk, state.companion.stop],
                                     clearable: true) { s in
                        state.companion.open = s
                    }
                }
                if let note = state.openShortcutNote {
                    Text(YituoCopy.localize(note)).font(T.callout).foregroundStyle(P.cutaway)
                }
                LabeledContent("紧急停止") { Keycap(text: "Esc Esc") }
                LabeledContent("额外停止键") {
                    ShortcutRecorder(current: state.companion.stop, others: [state.companion.talk, state.companion.open],
                                     clearable: true) { s in
                        state.companion.stop = s
                    }
                }
                if let note = state.shortcutNote {
                    Text(YituoCopy.localize(note)).font(T.callout).foregroundStyle(P.cutaway)
                }
                if state.companion.talk != .defaultTalk {
                    Button("恢复默认 ⌃Space") { state.companion.talk = .defaultTalk }.buttonStyle(LinkButton())
                }
            }

            Section(header: FormHeader("关于")) {
                HStack(spacing: 12) {
                    DropMark(size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(YituoConfig.appName).font(T.title)
                        Text("版本 \(Freefall.version) · 易拓 AI（gpt-codex）").font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                HStack {
                    Button("复制诊断报告") {
                        reportNote = state.pasteboard.write(state.diagnosticReport()) ? "已复制" : "复制失败"
                    }
                    if let reportNote { Text(reportNote).font(T.caption).foregroundStyle(P.ink2) }
                }
                Text(YituoCopy.diagnosticContents).font(T.callout).foregroundStyle(P.ink2)
            }
        }
    }

    static func appChoices(_ saved: String) -> [String] {
        var apps = AppState.shareableApps()
        if !saved.isEmpty, !apps.contains(saved) { apps.insert(saved, at: 0) }
        return apps
    }

    func permissionRow(_ name: String, _ ok: Bool, button: String = "打开设置", action: @escaping () -> Void) -> some View {
        LabeledContent(name) {
            HStack {
                Image(systemName: ok ? "checkmark.circle.fill" : "circle").foregroundStyle(ok ? P.landed : P.ink3)
                Button(button, action: action)
            }
        }
    }
}
