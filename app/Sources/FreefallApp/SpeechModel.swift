import Foundation
import FreefallClient
import FreefallCore
import SwiftUI

/// 本机离线语音模型管理控制器（状态机在 FreefallCore.SpeechInstall）。
final class SpeechModels: ObservableObject {
    @Published private(set) var flow = SpeechInstall()
    @Published var available = true
    @Published var needsRuntime = false
    @Published private(set) var removing: String?
    @Published private(set) var removalErrors: [String: String] = [:]
    private var process: Process?
    var tool: ([String]) throws -> (executable: String, arguments: [String]) = {
        let c = try BrainProcess.tool($0)
        return (c.executable, c.arguments)
    }

    init(preview: SpeechInstall? = nil) {
        if let preview { flow = preview }
    }

    func state(_ id: String) -> SpeechModelState { flow.state(id) }
    var working: String? { flow.working ?? removing }

    func refresh() {
        needsRuntime = false
        run(["status"]) { [weak self] line in
            if line == "unavailable" { self?.available = false }
            if line == "needs-runtime" { self?.needsRuntime = true }
            if LocalSpeechModel.status(line: line) != nil { self?.available = true; self?.flow.status(line: line) }
        } end: { _ in }
    }

    func install(_ id: String, then done: @escaping () -> Void) {
        guard process == nil, flow.begin(id) else { return }
        removalErrors[id] = nil
        run(["install", id]) { [weak self] line in
            self?.flow.install(line: line)
        } end: { [weak self] _ in
            if self?.flow.ended() == id { done() }
        }
    }

    func remove(_ id: String) {
        guard process == nil, working == nil else { return }
        removing = id
        removalErrors[id] = nil
        var output: [String] = []
        run(["remove", id]) { output.append($0) } end: { [weak self] ok in
            self?.removing = nil
            if let why = SpeechModelState.removalError(succeeded: ok, output: output) {
                self?.removalErrors[id] = why
                self?.refresh()
            } else {
                self?.flow.removed(id)
            }
        }
    }

    func cancel() {
        process?.terminate()
        process = nil
        removing = nil
        flow.cancel()
    }

    private func run(_ action: [String], line: @escaping (String) -> Void, end: @escaping (Bool) -> Void) {
        guard process == nil else { return }
        guard let cmd = try? tool(["speech-model"] + action) else {
            available = false
            return end(false)
        }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: cmd.executable)
        p.arguments = cmd.arguments
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        process = p
        func onMain(_ f: @escaping () -> Void) {
            DispatchQueue.main.async { [weak self] in if self?.process === p { f() } }
        }
        DispatchQueue.global().async {
            var ok = false
            if (try? p.run()) != nil {
                var buffer = Data()
                while case let d = out.fileHandleForReading.availableData, !d.isEmpty {
                    buffer.append(d)
                    while let nl = buffer.firstIndex(of: 10) {
                        let text = String(decoding: buffer[..<nl], as: UTF8.self)
                        buffer.removeSubrange(...nl)
                        onMain { line(text) }
                    }
                }
                p.waitUntilExit()
                ok = p.terminationStatus == 0
            }
            onMain { [weak self] in
                self?.process = nil
                end(ok)
            }
        }
    }
}

/// 设置 → 语音：本机语音识别选择与可选离线模型管理（全简体中文）。
struct SpeechRecognitionSection: View {
    @ObservedObject var state: AppState
    @StateObject private var models = SpeechModels()

    var body: some View {
        Section(header: FormHeader("语音识别")) {
            Picker("识别方式", selection: $state.speechModel) {
                Text("系统本机识别（免下载）").tag("")
                ForEach(LocalSpeechModel.all.filter { models.state($0.id) == .ready || $0.id == state.speechModel }) {
                    Text($0.name + "（本机）").tag($0.id)
                }
            }
            Text(YituoCopy.onDeviceSpeechHint).font(T.callout).foregroundStyle(P.ink2)
        }
        .onAppear { models.refresh() }

        if models.available && !models.needsRuntime {
            Section(header: FormHeader("可选高精度本机语音模型")) {
                ForEach(LocalSpeechModel.all) { row($0) }
            }
        }
    }

    func row(_ m: LocalSpeechModel) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(m.name)
                Text(m.size).font(T.caption).foregroundStyle(P.ink3)
                Spacer()
                switch models.state(m.id) {
                case .checking, .unavailable: ProgressView().controlSize(.small)
                case .missing, .failed:
                    Button("下载") { models.install(m.id) { state.speechModel = m.id } }
                        .disabled(models.working != nil || models.needsRuntime)
                case .downloading(let p):
                    ProgressView(value: p).frame(width: 110)
                    Text("\(Int(p * 100))%").font(T.mono.monospacedDigit()).foregroundStyle(P.ink2)
                    Button("取消") { models.cancel() }
                case .ready:
                    if state.speechModel == m.id {
                        Text("使用中").font(T.caption).foregroundStyle(P.landed)
                    } else {
                        Button("使用") { state.speechModel = m.id }
                    }
                    Button("删除") {
                        if state.speechModel == m.id { state.speechModel = "" }
                        models.remove(m.id)
                    }
                    .disabled(models.working != nil)
                }
            }
            Text(YituoCopy.speechModelNote(m.id)).font(T.callout).foregroundStyle(P.ink2)
            if case .failed(let why) = models.state(m.id) {
                Text(YituoCopy.localize(why)).font(T.callout).foregroundStyle(.red)
            }
            if let why = models.removalErrors[m.id] {
                Text(YituoCopy.localize(why)).font(T.callout).foregroundStyle(.red)
            }
        }
    }
}
