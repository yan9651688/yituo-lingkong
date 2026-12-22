import AppKit
import FreefallClient
import FreefallCore

/// 应用内更新检查、下载、验签安装与回退控制器（全简体中文，品牌统一为「易拓·灵控」）。
final class UpdateController: NSObject {
    enum Phase: Equatable {
        case idle
        case checking
        case available(UpdateCheck.Offer)
        case downloading(UpdateCheck.Offer, percent: Int)
        case ready(UpdateCheck.Offer, UpdateInstaller.Staged)
        case installing
    }

    let state: AppState
    let installer: UpdateInstaller
    let appURL: URL
    let current: String
    private(set) var phase: Phase = .idle { didSet { DispatchQueue.main.async { self.changed() } } }
    var changed: () -> Void = {}
    private var timer: Timer?
    private let work = DispatchQueue(label: "ai.yituo.lingkong.update")

    static var profile: URL {
        if let p = ProcessInfo.processInfo.environment["FREEFALL_UPDATE_PROFILE"], p.hasPrefix("/") {
            return URL(fileURLWithPath: p)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Freefall")
    }

    init(state: AppState, appURL: URL = Bundle.main.bundleURL,
         current: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0") {
        self.state = state
        self.appURL = appURL
        self.current = current
        installer = UpdateInstaller(profile: Self.profile)
        super.init()
    }

    func start() {
        installer.recordLaunch(version: current)
        state.brainHealth = { [weak self] ok in self?.brainResult(ok: ok) }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.dailyTick() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.dailyTick() }
    }

    var lastCheck: Date? { state.defaults.object(forKey: "updateLastCheck") as? Date }

    func dailyTick() {
        guard phase == .idle,
              UpdateCheck.shouldCheck(.daily, dailyOptIn: state.updateDaily, lastCheck: lastCheck) else { return }
        check(.daily)
    }

    var taskRunning: Bool {
        let activeTask = state.status == .connected && state.brainSession != nil
            && TaskBook.activeIndex(session: state.brainSession, in: state.tasks) != nil
        return activeTask || state.menuBarActivity.isActive || state.overlay.model.confirm != nil
            || !state.pendingText.isEmpty || state.session?.inputUnfinished == true
    }

    func runner() -> UpdateCheck.Runner? {
        guard let cmd = try? BrainLaunch.pythonCommand(
            UpdateCheck.module, install: BrainProcess.readInstall(), bundlePath: appURL.path,
            uvCandidates: BrainProcess.uvCandidates, exists: { FileManager.default.fileExists(atPath: $0) })
        else { return nil }
        return UpdateCheck.Runner(command: cmd)
    }

    // MARK: - 菜单标题

    var menuTitle: String {
        switch phase {
        case .idle: return "检查更新…"
        case .checking: return "正在检查更新…"
        case .available(let o): return "下载\(YituoConfig.appName) \(o.version)…"
        case .downloading(let o, let pct): return "正在下载 \(o.version)… \(pct)%"
        case .ready(let o, _): return "重启并安装 \(o.version)…"
        case .installing: return "正在安装…"
        }
    }

    var menuEnabled: Bool {
        switch phase {
        case .checking, .downloading, .installing: return false
        default: return true
        }
    }

    @objc func menuAction() {
        switch phase {
        case .idle: check(.user)
        case .available(let o): askToDownload(o)
        case .ready(let o, let s): askToRestart(o, s)
        default: break
        }
    }

    @objc func rollbackAction() { askToRollback() }

    // MARK: - 检查与下载流程

    func check(_ trigger: UpdateCheck.Trigger) {
        guard phase == .idle, UpdateCheck.shouldCheck(trigger, dailyOptIn: state.updateDaily, lastCheck: lastCheck) else { return }
        guard let r = runner() else {
            if trigger == .user { fail(YituoCopy.localize(BrainLaunch.notInstalledMessage), releases: nil) }
            return
        }
        phase = .checking
        let current = self.current
        work.async { [weak self] in
            let outcome = r.check(current: current)
            DispatchQueue.main.async {
                guard let self else { return }
                self.state.defaults.set(Date(), forKey: "updateLastCheck")
                self.phase = .idle
                self.handle(outcome, trigger: trigger)
            }
        }
    }

    func handle(_ outcome: UpdateCheck.Outcome, trigger: UpdateCheck.Trigger) {
        switch UpdateCheck.next(after: outcome, trigger: trigger) {
        case .askToDownload:
            if case .available(let o) = outcome {
                phase = .available(o)
                askToDownload(o)
            }
        case .notifyOnly:
            if case .available(let o) = outcome {
                phase = .available(o)
                state.updateNote = "发现新版本 \(o.version)（当前 \(o.current)）。"
            }
        case .tellUser(let words):
            let msg = YituoCopy.localize(words)
            switch outcome {
            case .noKey(_, let u): tell(msg, releases: u)
            case .failed(_, let u): fail(msg, releases: u)
            default: tell(msg, releases: nil)
            }
        case .stayQuiet:
            break
        }
    }

    func askToDownload(_ o: UpdateCheck.Offer) {
        state.updateNote = nil
        let a = alert("发现新版本 \(YituoConfig.appName) \(o.version)",
                      "当前版本 \(o.current)，安装包大小 \(ByteCountFormatter.string(fromByteCount: o.asset.size, countStyle: .file))，安装前会自动校验完整性。",
                      buttons: ["立即下载", "稍后", "查看更新说明"])
        switch a {
        case .alertFirstButtonReturn: download(o)
        case .alertThirdButtonReturn: if let u = o.notesURL { NSWorkspace.shared.open(u) }
        default: break
        }
    }

    func download(_ o: UpdateCheck.Offer) {
        guard let r = runner() else { return fail(YituoCopy.localize(BrainLaunch.notInstalledMessage), releases: nil) }
        phase = .downloading(o, percent: 0)
        let dir = installer.updatesDir.path, current = self.current, app = appURL, installer = self.installer
        work.async { [weak self] in
            let outcome = r.download(current: current, to: dir) { done, total in
                let pct = Int(done * 100 / max(total, 1))
                DispatchQueue.main.async {
                    guard let self, case .downloading(let o2, let old) = self.phase, old != pct else { return }
                    self.phase = .downloading(o2, percent: pct)
                }
            }
            guard case .downloaded(let got) = outcome, let path = got.path else {
                DispatchQueue.main.async {
                    self?.phase = .idle
                    if case .failed(let why, let u) = outcome { self?.fail(YituoCopy.localize(why), releases: u ?? o.releasesURL) }
                    else { self?.fail("更新信息无法读取，请稍后重试。", releases: o.releasesURL) }
                }
                return
            }
            let staged: Result<UpdateInstaller.Staged, Error> = Result {
                try installer.stage(dmg: URL(fileURLWithPath: path), runningApp: app, expectedVersion: got.version,
                                    manifestTeamID: got.asset.teamID)
            }
            try? FileManager.default.removeItem(atPath: path)
            DispatchQueue.main.async {
                guard let self else { return }
                switch staged {
                case .success(let s):
                    self.phase = .ready(got, s)
                    self.askToRestart(got, s)
                case .failure(let e):
                    self.phase = .idle
                    let msg = (e as? UpdateInstall.Failure)?.message ?? e.localizedDescription
                    self.fail(YituoCopy.localize(msg), releases: got.releasesURL)
                }
            }
        }
    }

    func askToRestart(_ o: UpdateCheck.Offer, _ s: UpdateInstaller.Staged) {
        var info = "\(YituoConfig.appName) \(o.version) 已下载并校验完成，应用将自动重启并完成更新。"
        if let note = s.note { info += "\n\n" + YituoCopy.localize(note) }
        let a = alert("更新已就绪，是否立即重启安装？", info, buttons: ["重启并安装", "稍后"], safeDefault: 1)
        guard a == .alertFirstButtonReturn else { return }
        if case .waitForTask(let why) = UpdateCheck.installGate(taskRunning: taskRunning) {
            tell(YituoCopy.localize(why), releases: nil)
            return
        }
        install(s)
    }

    func install(_ s: UpdateInstaller.Staged) {
        guard !appURL.path.contains("/AppTranslocation/") else {
            return fail("当前正在从临时路径运行，请先将\(YituoConfig.appName)拖入「应用程序」文件夹后再检查更新。", releases: nil)
        }
        phase = .installing
        state.session?.close()
        state.brain.stop()
        do {
            try installer.install(s, runningApp: appURL)
        } catch {
            phase = .idle
            installer.cleanDownloads(runningApp: appURL)
            state.connect()
            let msg = (error as? UpdateInstall.Failure)?.message ?? error.localizedDescription
            return fail(YituoCopy.localize(msg), releases: nil)
        }
        relaunch()
    }

    func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$2\"", "sh",
                       String(ProcessInfo.processInfo.processIdentifier), appURL.path]
        try? p.run()
        NSApp.terminate(nil)
    }

    // MARK: - 回退

    func brainResult(ok: Bool) {
        if case .offerRollback = installer.recordBrain(ok: ok, version: current) {
            changed()
            DispatchQueue.main.async { self.askToRollback() }
        }
    }

    func askToRollback() {
        guard let old = installer.rollbackVersion else { return }
        let a = alert("是否回退到\(YituoConfig.appName) \(old)？",
                      "当前版本 \(current) 连续两次未能启动运行引擎，回退将恢复到更新前的版本。",
                      buttons: ["回退到 \(old)", "保留 \(current)"], safeDefault: 1)
        guard a == .alertFirstButtonReturn else { return }
        if case .waitForTask(let why) = UpdateCheck.installGate(taskRunning: taskRunning) {
            return tell(YituoCopy.localize(why), releases: nil)
        }
        state.session?.close()
        state.brain.stop()
        do {
            try installer.rollback(runningApp: appURL)
        } catch {
            state.connect()
            let msg = (error as? UpdateInstall.Failure)?.message ?? error.localizedDescription
            return fail(YituoCopy.localize(msg), releases: nil)
        }
        relaunch()
    }

    // MARK: - 弹窗封装

    func fail(_ words: String, releases: URL?) {
        if alert("无法完成更新", words, buttons: releases == nil ? ["好"] : ["好", "前往下载页"])
            == .alertSecondButtonReturn, let releases {
            NSWorkspace.shared.open(releases)
        }
    }

    func tell(_ words: String, releases: URL?) {
        if alert(words, "", buttons: releases == nil ? ["好"] : ["好", "前往下载页"]) == .alertSecondButtonReturn,
           let releases {
            NSWorkspace.shared.open(releases)
        }
    }

    @discardableResult
    func alert(_ title: String, _ info: String, buttons: [String], safeDefault: Int? = nil) -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        for b in buttons { a.addButton(withTitle: b) }
        if let i = safeDefault, a.buttons.indices.contains(i) {
            for b in a.buttons { b.keyEquivalent = "" }
            a.buttons[i].keyEquivalent = "\r"
            a.window.initialFirstResponder = a.buttons[i]
        }
        return a.runModal()
    }
}
