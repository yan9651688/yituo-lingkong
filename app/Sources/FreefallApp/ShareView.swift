import FreefallClient
import FreefallCore
import SwiftUI

/// 首次发送画面前的知情同意确认视图（全简体中文）。
struct ShareConsent: View {
    @ObservedObject var state: AppState
    var accepted: () -> Void
    @ViewState var apps: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(state.disclosureText)
                .font(T.body).foregroundStyle(P.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.bottom, 10)
            if state.captureMode == .app {
                HStack(spacing: 8) {
                    Text("共享应用").font(T.callout).foregroundStyle(P.ink2)
                    Picker("", selection: $state.privateApp) {
                        Text("选择应用").tag("")
                        ForEach(apps, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().frame(width: 200)
                    .accessibilityLabel("隐私模式共享应用")
                }
                .padding(.bottom, 6)
                Text(state.sendingText).font(T.callout).foregroundStyle(P.ink2).padding(.bottom, 12)
            } else {
                Text(YituoCopy.privateModeHint).font(T.callout).foregroundStyle(P.ink2).padding(.bottom, 12)
            }
            HStack(spacing: 10) {
                Button("我知道了") {
                    state.acceptDisclosure()
                    accepted()
                }
                .buttonStyle(PrimaryButton())
                .disabled(state.captureMode == .app && state.sharedApp == nil)
                Button(state.captureMode == .screen ? "改用隐私模式" : "共享整个屏幕") {
                    state.captureMode = state.captureMode == .screen ? .app : .screen
                }
                .buttonStyle(LinkButton())
            }
        }
        .onAppear { apps = SettingsView.appChoices(state.privateApp) }
    }
}

/// 独立知情同意确认弹窗。
struct DisclosureView: View {
    @ObservedObject var state: AppState
    var done: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                DropMark(size: 28)
                Text("开始前的数据说明").font(T.title).foregroundStyle(P.ink)
            }
            .padding(.bottom, 14)
            ShareConsent(state: state, accepted: done)
            Spacer(minLength: 0)
        }
        .padding(28)
        .frame(width: 480, height: 260, alignment: .topLeading)
        .background(P.surface)
    }
}
