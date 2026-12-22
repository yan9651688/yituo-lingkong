import FreefallClient
import FreefallCore
import SwiftUI

/// 引导第 3 步：语音控制（全简体中文，移除 OpenAI 云端语音合成，默认本机系统离线识别 + 可选本机离线语音模型）。
extension OnboardingView {
    @ViewBuilder var voiceStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("在任意应用中按住").font(.system(.title3, weight: .semibold)).foregroundStyle(OB.ink)
                if state.companion.talk == .defaultTalk {
                    OBKeycap(text: "⌃ control")
                    Text("+").font(.title3).foregroundStyle(OB.ink2)
                    OBKeycap(text: "空格")
                } else {
                    OBKeycap(text: state.companion.talk.display)
                }
                Text("说话").font(.system(.title3, weight: .semibold)).foregroundStyle(OB.ink)
            }
            .accessibilityElement(children: .ignore)
            .obLabel("按住 \(state.companion.talk.display) 即可随时语音下达指令")

            speechModelList

            OBSwitch(title: "同时语音朗读回复", detail: "默认关闭，回答始终以文字显示在屏幕上。",
                     isOn: $state.voiceOn, hint: "开启后使用本机系统语音朗读回复")
            if state.voiceOn {
                HStack(spacing: 12) {
                    Button { state.playTestReply("你好，我是\(YituoConfig.appName)。") } label: {
                        Label("试听本机语音", systemImage: "speaker.wave.2.fill").labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(OBSecondaryButton())
                    .obControl("试听本机语音", hint: "播放一段测试语音")
                    Text("使用 macOS 系统语音本机播报。")
                        .font(.callout).foregroundStyle(OB.ink2)
                }
            }
        }
        .onAppear { if !isStatic { speech.refresh() } }
    }

    // MARK: 语音转文字

    @ViewBuilder var speechModelList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("语音识别").font(.system(.headline)).foregroundStyle(OB.ink)
                .obLabel("语音识别").accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                systemSpeechRow
                if speech.available && !speech.needsRuntime {
                    ForEach(LocalSpeechModel.all) { m in
                        Rectangle().fill(OB.line).frame(height: 1).padding(.leading, 14)
                        speechRow(m)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 14).fill(OB.card))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(OB.line, lineWidth: 1))
            Text(speechNote)
                .font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }

    var speechNote: String {
        state.speechModel.isEmpty
            ? YituoCopy.onDeviceSpeechHint
            : "已启用本机离线语音模型，录音仅保留在你的 Mac 上，实时语音流模式保持关闭。"
    }

    var systemSpeechRow: some View {
        let on = state.speechModel.isEmpty
        return HStack(spacing: 12) {
            Image(systemName: on ? "checkmark.circle.fill" : "desktopcomputer")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(on ? OB.accentText : OB.ink2)
                .frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("系统本机识别").font(.system(.body, weight: .semibold)).foregroundStyle(OB.ink)
                Text("免下载，直接调用 macOS 本机离线语音识别。")
                    .font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if on {
                OBStatusTag(on: true, onText: "使用中").obLabel("系统本机识别：使用中")
            } else {
                Button("使用") { state.speechModel = "" }
                    .buttonStyle(OBSecondaryButton())
                    .obControl("使用系统本机识别", hint: "免下载，由 macOS 本机离线识别语音")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    func speechRow(_ m: LocalSpeechModel) -> some View {
        let s = speech.state(m.id)
        let inUse = state.speechModel == m.id && s == .ready
        return HStack(spacing: 12) {
            Image(systemName: inUse ? "checkmark.circle.fill" : "waveform")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(inUse ? OB.accentText : OB.ink2)
                .frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(m.name).font(.system(.body, weight: .semibold)).foregroundStyle(OB.ink)
                    Text(m.isDefault ? "推荐 · \(m.size)" : m.size).font(.callout).foregroundStyle(OB.ink2)
                }
                if case .downloading(let p) = s {
                    HStack(spacing: 8) {
                        OBProgressBar(value: p).frame(width: 180)
                        Text("下载中 \(Int(p * 100))%").font(.callout.monospacedDigit()).foregroundStyle(OB.ink2)
                    }
                } else if case .failed(let why) = s {
                    Text(YituoCopy.localize(why)).font(.callout).foregroundStyle(OB.ink).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(YituoCopy.speechModelNote(m.id)).font(.callout).foregroundStyle(OB.ink2).lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            speechAction(m, s, inUse: inUse)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder func speechAction(_ m: LocalSpeechModel, _ s: SpeechModelState, inUse: Bool) -> some View {
        switch s {
        case .checking, .unavailable:
            if speech.available && !speech.needsRuntime && !isStatic { ProgressView().controlSize(.small) }
        case .missing, .failed:
            Button(s == .missing ? "下载" : "重试") { download(m) }
                .buttonStyle(OBSecondaryButton())
                .disabled(speech.working != nil || speech.needsRuntime || !speech.available)
                .obControl("下载 \(m.name)", hint: "下载本机离线语音模型（\(m.size)）")
        case .downloading:
            Button("取消") { speech.cancel() }
                .buttonStyle(OBSecondaryButton())
                .obControl("取消下载", hint: "停止下载 \(m.name)")
        case .ready:
            if inUse {
                OBStatusTag(on: true, onText: "使用中").obLabel("\(m.name)：使用中")
            } else {
                Button("使用") { state.speechModel = m.id }
                    .buttonStyle(OBSecondaryButton())
                    .obControl("使用 \(m.name)", hint: "使用已下载的本机语音模型")
            }
        }
    }

    func download(_ m: LocalSpeechModel) {
        speech.install(m.id) { [state] in state.speechModel = m.id }
    }
}

struct OBProgressBar: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(OB.line)
                Capsule().fill(OB.action).frame(width: g.size.width * min(1, max(0, value)))
            }
        }
        .frame(height: 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("下载进度")
        .accessibilityValue("\(Int(value * 100))%")
    }
}
