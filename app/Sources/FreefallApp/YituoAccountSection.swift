import AppKit
import FreefallClient
import FreefallCore
import SwiftUI

/// 管理易拓账号的单一设备授权流程、本地账号资料与 /v1/models 视觉模型目录。
/// 密钥仅存入 macOS 钥匙串（service: ai.yituo.lingkong, account: YITUO_API_KEY），绝不写入 UserDefaults 或日志。
final class YituoAccountController: ObservableObject, @unchecked Sendable {
    enum Phase: Equatable {
        case signedOut
        case starting
        case awaitingApproval(userCode: String, links: YituoBrowserLinks)
        case signedIn(YituoUserProfile)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .signedOut
    @Published private(set) var models: [YituoModelOption] = []
    @Published private(set) var loadingModels = false
    @Published private(set) var modelError: String?

    private static let userDefaultsKey = "yituo.userProfile.v1"
    private static let groupDefaultsKey = "yituo.tokenGroup.v1"

    private var activeFlowID: UUID?
    private var pollTask: Task<Void, Never>?

    init() {
        restoreSession()
    }

    var isSignedIn: Bool {
        if case .signedIn = phase { return true }
        return false
    }

    var currentUser: YituoUserProfile? {
        if case .signedIn(let user) = phase { return user }
        return nil
    }

    func restoreSession(defaults: UserDefaults = AppState.store) {
        guard KeychainStore.has(account: YituoConfig.keyAccount) else {
            clearStoredProfile(defaults: defaults)
            phase = .signedOut
            return
        }
        if let data = defaults.data(forKey: Self.userDefaultsKey),
           let user = try? JSONDecoder().decode(YituoUserProfile.self, from: data) {
            phase = .signedIn(user)
        } else {
            phase = .signedIn(YituoUserProfile(id: 0, username: "yituo", displayName: "易拓账号"))
        }
    }

    /// 发起登录或注册流程：先终止旧流程，只请求一次 /device。
    func startSignIn(mode: EntryMode, state: AppState) {
        cancelSignIn(resetToIdle: false)
        let flowID = UUID()
        activeFlowID = flowID
        phase = .starting
        modelError = nil

        pollTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let startedAt = Date()
                let device = try await YituoAuth.startDevice()
                guard self.activeFlowID == flowID else { return }
                let links = try YituoAuth.buildBrowserLinks(device: device)
                self.phase = .awaitingApproval(userCode: device.userCode, links: links)
                NSWorkspace.shared.open(mode == .register ? links.register : links.login)

                let grant = try await YituoAuth.pollUntilGranted(device: device, startedAt: startedAt)
                guard self.activeFlowID == flowID else { return }

                // 先安全落盘钥匙串，保存成功后再切换登录态（YITUO_APP_AUTH_AGENT.md §6.1）
                guard KeychainStore.save(grant.apiKey, account: YituoConfig.keyAccount) else {
                    self.phase = .failed("无法保存密钥到系统钥匙串，请重试。")
                    return
                }
                self.saveProfile(grant.user, group: grant.group, defaults: state.defaults)
                self.activeFlowID = nil
                self.pollTask = nil
                self.phase = .signedIn(grant.user)

                state.provider = YituoConfig.providerName
                state.keySaved(account: YituoConfig.keyAccount)
                await self.refreshModels(state: state)
            } catch is CancellationError {
                guard self.activeFlowID == flowID else { return }
                self.activeFlowID = nil
                self.pollTask = nil
                self.restoreSession(defaults: state.defaults)
            } catch let err as YituoAuthError {
                guard self.activeFlowID == flowID else { return }
                self.activeFlowID = nil
                self.pollTask = nil
                self.phase = .failed(err.message)
            } catch {
                guard self.activeFlowID == flowID else { return }
                self.activeFlowID = nil
                self.pollTask = nil
                self.phase = .failed("登录失败，请重新尝试。")
            }
        }
    }

    enum EntryMode { case login, register }

    func cancelSignIn(resetToIdle: Bool = true) {
        activeFlowID = nil
        pollTask?.cancel()
        pollTask = nil
        if resetToIdle {
            restoreSession()
        }
    }

    func reopenBrowser(register: Bool = false) {
        if case .awaitingApproval(_, let links) = phase {
            NSWorkspace.shared.open(register ? links.register : links.login)
        }
    }

    /// 退出登录：清除钥匙串密钥与本地资料，终止在途轮询。
    func signOut(state: AppState) {
        cancelSignIn(resetToIdle: false)
        KeychainStore.delete(account: YituoConfig.keyAccount)
        clearStoredProfile(defaults: state.defaults)
        models = []
        modelError = nil
        phase = .signedOut
        if state.provider == YituoConfig.providerName {
            state.provider = ModelChoice.defaultProvider
            state.model = ModelChoice.defaultModel
            state.applyBrainSettings()
        }
    }

    /// 拉取 /v1/models 并筛选可用视觉模型；若返回 401，清理失效凭据回到未登录。
    @MainActor
    func refreshModels(state: AppState) async {
        guard let key = KeychainStore.read(account: YituoConfig.keyAccount), !key.isEmpty else {
            signOut(state: state)
            return
        }
        loadingModels = true
        modelError = nil
        defer { loadingModels = false }

        do {
            let fetched = try await YituoModelCatalog.fetchModels(apiKey: key)
            models = fetched
            if state.provider == YituoConfig.providerName {
                let current = state.model.trimmingCharacters(in: .whitespacesAndNewlines)
                if let first = fetched.first, (current.isEmpty || !fetched.contains(where: { $0.id == current })) {
                    state.model = first.id
                    state.applyBrainSettings()
                }
            }
        } catch YituoModelError.unauthorized {
            signOut(state: state)
            phase = .failed("授权已失效，请重新登录。")
        } catch let err as YituoModelError {
            modelError = err.localizedDescription
        } catch {
            modelError = "无法获取模型列表。"
        }
    }

    private func saveProfile(_ user: YituoUserProfile, group: String, defaults: UserDefaults) {
        if let encoded = try? JSONEncoder().encode(user) {
            defaults.set(encoded, forKey: Self.userDefaultsKey)
        }
        defaults.set(group, forKey: Self.groupDefaultsKey)
    }

    private func clearStoredProfile(defaults: UserDefaults) {
        defaults.removeObject(forKey: Self.userDefaultsKey)
        defaults.removeObject(forKey: Self.groupDefaultsKey)
    }
}

/// 易拓账号卡片：挂载于 Onboarding 与 Settings > Models，遵循界面极简文案规范。
struct YituoAccountSection: View {
    @ObservedObject var state: AppState
    @ObservedObject var controller: YituoAccountController
    var compact: Bool = false

    init(state: AppState, compact: Bool = false) {
        self.state = state
        self.controller = state.yituoAccount
        self.compact = compact
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("易拓账号").font(.system(.headline))
                Spacer()
                if controller.isSignedIn, state.provider == YituoConfig.providerName {
                    Label("使用中", systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.green)
                }
            }

            switch controller.phase {
            case .signedOut:
                HStack(spacing: 10) {
                    Button("使用易拓账号登录") {
                        controller.startSignIn(mode: .login, state: state)
                    }
                    .buttonStyle(.borderedProminent)
                    Button("注册易拓账号") {
                        controller.startSignIn(mode: .register, state: state)
                    }
                    .buttonStyle(.bordered)
                }

            case .starting:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在发起授权").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("取消") { controller.cancelSignIn() }
                }

            case .awaitingApproval(let userCode, _):
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Text(userCode)
                            .font(.system(.title3, design: .monospaced).weight(.bold))
                            .textSelection(.enabled)
                        Spacer()
                        ProgressView().controlSize(.small)
                    }
                    Text("请确认网页授权码与此一致，然后点击“授权”。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Button("重新打开网页") { controller.reopenBrowser() }
                        Button("去注册") { controller.reopenBrowser(register: true) }
                        Spacer()
                        Button("取消") { controller.cancelSignIn() }
                    }
                }

            case .signedIn(let user):
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("已登录：\(user.displayName)").font(.callout)
                        Spacer()
                        if state.provider != YituoConfig.providerName {
                            Button("切换到易拓") {
                                state.provider = YituoConfig.providerName
                                if let first = controller.models.first, state.model.isEmpty {
                                    state.model = first.id
                                }
                                state.applyBrainSettings()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        Button("退出登录") { controller.signOut(state: state) }
                    }

                    if !controller.models.isEmpty {
                        HStack(spacing: 8) {
                            Picker("模型", selection: Binding(
                                get: { state.provider == YituoConfig.providerName ? state.model : (controller.models.first?.id ?? "") },
                                set: { chosen in
                                    state.provider = YituoConfig.providerName
                                    state.model = chosen
                                    state.applyBrainSettings()
                                }
                            )) {
                                ForEach(controller.models) { item in
                                    Text(item.id).font(.system(.body, design: .monospaced)).tag(item.id)
                                }
                            }
                            Button("刷新") {
                                Task { await controller.refreshModels(state: state) }
                            }
                            .disabled(controller.loadingModels)
                        }
                    } else if controller.loadingModels {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("正在加载模型").font(.callout).foregroundStyle(.secondary)
                        }
                    } else {
                        Button("加载模型列表") {
                            Task { await controller.refreshModels(state: state) }
                        }
                    }

                    if let err = controller.modelError {
                        Text(err).font(.caption).foregroundStyle(.red)
                    }
                }

            case .failed(let message):
                VStack(alignment: .leading, spacing: 8) {
                    Text(message).font(.callout).foregroundStyle(.red)
                    HStack(spacing: 10) {
                        Button("重新登录") {
                            controller.startSignIn(mode: .login, state: state)
                        }
                        .buttonStyle(.borderedProminent)
                        Button("注册易拓账号") {
                            controller.startSignIn(mode: .register, state: state)
                        }
                    }
                }
            }
        }
        .padding(compact ? 12 : 4)
        .background(compact ? RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.08)) : nil)
        .task {
            if controller.isSignedIn, controller.models.isEmpty, !controller.loadingModels {
                await controller.refreshModels(state: state)
            }
        }
    }
}
