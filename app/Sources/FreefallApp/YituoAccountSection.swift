import AppKit
import FreefallClient
import FreefallCore
import SwiftUI

/// 管理易拓账号的直接登录/注册状态、2FA、本地账号资料与 gpt-codex 纯 GPT 视觉模型目录。
/// 密钥仅存入 macOS 钥匙串（service: ai.yituo.lingkong, account: YITUO_API_KEY），密码与短期会话绝不落盘。
final class YituoAccountController: ObservableObject, @unchecked Sendable {
    enum Phase: Equatable {
        case signedOut
        case submitting(String)
        case twoFA(flowToken: String)
        case signedIn(YituoUserProfile)
    }

    @Published private(set) var phase: Phase = .signedOut
    @Published private(set) var models: [YituoModelOption] = []
    @Published private(set) var loadingModels = false
    @Published private(set) var modelError: String?
    @Published var authError: String?

    private static let userDefaultsKey = "yituo.userProfile.v1"
    private static let groupDefaultsKey = "yituo.tokenGroup.v1"
    private static let preferredModelDefaultsKey = "yituo.preferredModel.v1"

    private var activeTask: Task<Void, Never>?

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

    var isSubmitting: Bool {
        if case .submitting = phase { return true }
        return false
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

    /// 用户名密码直接登录并领取用户 gpt-codex 分组 GPT 令牌。
    func login(username: String, password: String, state: AppState) {
        activeTask?.cancel()
        authError = nil
        modelError = nil
        phase = .submitting("正在登录…")

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let outcome = try await YituoAuth.login(username: username, password: password)
                guard !Task.isCancelled else { return }
                switch outcome {
                case .granted(let grant):
                    await self.finishSignIn(grant, state: state)
                case .requiresTwoFA(let challenge):
                    self.phase = .twoFA(flowToken: challenge.flowToken)
                }
            } catch is CancellationError {
                return
            } catch let err as YituoAuthError {
                self.phase = .signedOut
                self.authError = err.message
            } catch {
                self.phase = .signedOut
                self.authError = "登录失败，请稍后重试。"
            }
        }
    }

    /// 提交登录二步验证码。
    func verifyTwoFA(flowToken: String, code: String, state: AppState) {
        activeTask?.cancel()
        authError = nil
        phase = .submitting("正在验证…")

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let grant = try await YituoAuth.verifyTwoFA(flowToken: flowToken, code: code)
                guard !Task.isCancelled else { return }
                await self.finishSignIn(grant, state: state)
            } catch is CancellationError {
                return
            } catch let err as YituoAuthError {
                self.phase = .twoFA(flowToken: flowToken)
                self.authError = err.message
            } catch {
                self.phase = .twoFA(flowToken: flowToken)
                self.authError = "验证失败，请重试。"
            }
        }
    }

    /// 直接注册易拓账号并自动登录领取 gpt-codex 令牌。
    func register(username: String, password: String, sliderToken: String, state: AppState, onResetSlider: @escaping () -> Void) {
        activeTask?.cancel()
        authError = nil
        modelError = nil
        phase = .submitting("正在注册并登录…")

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let grant = try await YituoAuth.register(
                    username: username,
                    password: password,
                    sliderToken: sliderToken
                )
                guard !Task.isCancelled else { return }
                await self.finishSignIn(grant, state: state)
            } catch is CancellationError {
                return
            } catch let err as YituoAuthError {
                self.phase = .signedOut
                self.authError = err.message
                onResetSlider()
            } catch {
                self.phase = .signedOut
                self.authError = "注册失败，请重试。"
                onResetSlider()
            }
        }
    }

    func backToSignIn() {
        activeTask?.cancel()
        activeTask = nil
        authError = nil
        phase = .signedOut
    }

    @MainActor
    private func finishSignIn(_ grant: YituoGrant, state: AppState) async {
        guard KeychainStore.save(grant.apiKey, account: YituoConfig.keyAccount) else {
            phase = .signedOut
            authError = "无法保存密钥到系统钥匙串，请重试。"
            return
        }
        saveProfile(grant.user, group: grant.group, preferredModel: grant.recommendedModel, defaults: state.defaults)
        activeTask = nil
        authError = nil
        phase = .signedIn(grant.user)

        state.provider = YituoConfig.providerName
        state.model = grant.recommendedModel
        state.keySaved(account: YituoConfig.keyAccount)
        await refreshModels(state: state)
    }

    /// 退出登录：清除钥匙串密钥与本地资料，始终留在易拓未登录态，绝不回退其他模型商。
    func signOut(state: AppState) {
        activeTask?.cancel()
        activeTask = nil
        KeychainStore.delete(account: YituoConfig.keyAccount)
        clearStoredProfile(defaults: state.defaults)
        models = []
        modelError = nil
        authError = nil
        phase = .signedOut
        state.provider = YituoConfig.providerName
        state.model = YituoConfig.defaultModel
        state.applyBrainSettings()
    }

    /// 拉取 /v1/models 并筛选 gpt-codex 分组下的 GPT 看屏模型（0 Claude）。
    @MainActor
    func refreshModels(state: AppState) async {
        guard let key = KeychainStore.read(account: YituoConfig.keyAccount), !key.isEmpty else {
            signOut(state: state)
            return
        }
        loadingModels = true
        modelError = nil
        defer { loadingModels = false }

        let preferred = state.defaults.string(forKey: Self.preferredModelDefaultsKey) ?? YituoConfig.defaultModel
        do {
            let fetched = try await YituoModelCatalog.fetchModels(apiKey: key, preferred: preferred)
            models = fetched
            state.provider = YituoConfig.providerName
            let current = state.model.trimmingCharacters(in: .whitespacesAndNewlines)
            if let first = fetched.first, (current.isEmpty || !fetched.contains(where: { $0.id == current })) {
                state.model = first.id
                state.applyBrainSettings()
            }
        } catch YituoModelError.unauthorized {
            signOut(state: state)
            authError = "登录已失效，请重新登录。"
        } catch let err as YituoModelError {
            modelError = err.localizedDescription
        } catch {
            modelError = "无法获取模型列表。"
        }
    }

    private func saveProfile(_ user: YituoUserProfile, group: String, preferredModel: String, defaults: UserDefaults) {
        if let encoded = try? JSONEncoder().encode(user) {
            defaults.set(encoded, forKey: Self.userDefaultsKey)
        }
        defaults.set(group, forKey: Self.groupDefaultsKey)
        defaults.set(preferredModel, forKey: Self.preferredModelDefaultsKey)
    }

    private func clearStoredProfile(defaults: UserDefaults) {
        defaults.removeObject(forKey: Self.userDefaultsKey)
        defaults.removeObject(forKey: Self.groupDefaultsKey)
        defaults.removeObject(forKey: Self.preferredModelDefaultsKey)
    }
}

/// 易拓原生拼图滑块验证（用于客户端内直接注册）。
struct YituoSliderCaptchaView: View {
    enum Feedback {
        case loading, ready, checking, verified, failed, off, error
    }

    @Binding var sliderToken: String?
    @State private var challenge: YituoSliderChallenge?
    @State private var feedback: Feedback = .loading
    @State private var dragX: CGFloat = 0
    @State private var dragStartAt: Date?
    @State private var trail: [YituoSliderPoint] = []
    @State private var bgImage: NSImage?
    @State private var pieceImage: NSImage?
    @State private var requestSeq = 0

    private let viewWidth: CGFloat = 300

    var body: some View {
        if feedback == .off {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("安全验证").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        Task { await loadChallenge(initialFeedback: .ready) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .disabled(feedback == .checking)
                    .help("换一张")
                }

                if let c = challenge {
                    let scale = viewWidth / CGFloat(c.width)
                    let viewHeight = CGFloat(c.height) * scale
                    let pieceW = CGFloat(c.pieceWidth) * scale
                    let pieceH = CGFloat(c.pieceHeight) * scale
                    let pieceTop = CGFloat(c.pieceY) * scale
                    let maxDrag = max(1, viewWidth - pieceW)

                    ZStack(alignment: .topLeading) {
                        if let bg = bgImage {
                            Image(nsImage: bg)
                                .resizable()
                                .frame(width: viewWidth, height: viewHeight)
                        } else {
                            Rectangle().fill(Color.secondary.opacity(0.12))
                                .frame(width: viewWidth, height: viewHeight)
                        }
                        if let piece = pieceImage {
                            Image(nsImage: piece)
                                .resizable()
                                .frame(width: pieceW, height: pieceH)
                                .offset(x: dragX, y: pieceTop)
                        }
                        if feedback == .verified {
                            Color.green.opacity(0.2)
                                .overlay(
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.title)
                                        .foregroundStyle(.green)
                                )
                        }
                    }
                    .frame(width: viewWidth, height: viewHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25), lineWidth: 1))

                    sliderTrack(challenge: c, maxDrag: maxDrag, scale: scale)
                } else {
                    HStack(spacing: 8) {
                        if feedback == .loading { ProgressView().controlSize(.small) }
                        Text(hintText).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(width: viewWidth, height: 34)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
                }
            }
            .task { await loadChallenge(initialFeedback: .ready) }
        }
    }

    private func sliderTrack(challenge: YituoSliderChallenge, maxDrag: CGFloat, scale: CGFloat) -> some View {
        let handleW: CGFloat = 40
        let trackMax = max(1, viewWidth - handleW)
        let ratio = maxDrag > 0 ? min(1, max(0, dragX / maxDrag)) : 0
        let handleOffset = ratio * trackMax
        let locked = feedback == .loading || feedback == .checking || feedback == .verified

        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.secondary.opacity(0.10))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(borderColor, lineWidth: 1))
            RoundedRectangle(cornerRadius: 8)
                .fill(fillColor)
                .frame(width: max(handleW, handleOffset + handleW))
            Text(hintText)
                .font(.caption)
                .foregroundStyle(feedback == .verified ? .green : (feedback == .failed ? .red : .secondary))
                .frame(maxWidth: .infinity)
            RoundedRectangle(cornerRadius: 7)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.35), lineWidth: 1))
                .overlay(
                    Image(systemName: feedback == .verified ? "checkmark" : "chevron.right.2")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(feedback == .verified ? .green : .primary)
                )
                .frame(width: handleW, height: 30)
                .offset(x: handleOffset)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard !locked else { return }
                            if dragStartAt == nil {
                                dragStartAt = Date()
                                trail = [YituoSliderPoint(x: 0, y: 0, t: 0)]
                                feedback = .ready
                            }
                            let clamped = min(trackMax, max(0, value.translation.width))
                            let nextRatio = trackMax > 0 ? clamped / trackMax : 0
                            dragX = nextRatio * maxDrag
                            let imgX = Int((dragX / scale).rounded())
                            let imgY = Int((value.translation.height / scale).rounded())
                            let elapsed = Int((Date().timeIntervalSince(dragStartAt ?? Date())) * 1000)
                            if trail.count >= 200 { trail.remove(at: 1) }
                            trail.append(YituoSliderPoint(x: imgX, y: imgY, t: max(0, elapsed)))
                        }
                        .onEnded { _ in
                            guard !locked, let started = dragStartAt else { return }
                            let elapsed = max(1, Int(Date().timeIntervalSince(started) * 1000))
                            let finalX = Int((dragX / scale).rounded())
                            let points = trail + [YituoSliderPoint(x: finalX, y: trail.last?.y ?? 0, t: elapsed)]
                            dragStartAt = nil
                            Task { await submit(challengeID: challenge.challengeID, x: finalX, durationMs: elapsed, trail: points) }
                        }
                )
        }
        .frame(width: viewWidth, height: 32)
    }

    private var hintText: String {
        switch feedback {
        case .loading: return "正在加载验证…"
        case .ready: return "向右拖动滑块拼合图片"
        case .checking: return "正在验证…"
        case .verified: return "验证通过"
        case .failed: return "未对准，请重试"
        case .off: return ""
        case .error: return "加载失败，点右上角刷新"
        }
    }

    private var borderColor: Color {
        switch feedback {
        case .verified: return .green.opacity(0.6)
        case .failed, .error: return .red.opacity(0.5)
        default: return Color.secondary.opacity(0.25)
        }
    }

    private var fillColor: Color {
        switch feedback {
        case .verified: return .green.opacity(0.18)
        case .failed: return .red.opacity(0.14)
        default: return Color.accentColor.opacity(0.14)
        }
    }

    private static func decodeDataURL(_ raw: String) -> NSImage? {
        let base64: String
        if let comma = raw.firstIndex(of: ",") {
            base64 = String(raw[raw.index(after: comma)...])
        } else {
            base64 = raw
        }
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else { return nil }
        return NSImage(data: data)
    }

    @MainActor
    private func loadChallenge(initialFeedback: Feedback) async {
        requestSeq += 1
        let seq = requestSeq
        challenge = nil
        bgImage = nil
        pieceImage = nil
        dragX = 0
        dragStartAt = nil
        trail = []
        sliderToken = nil
        feedback = .loading
        do {
            let loaded = try await YituoAuth.fetchSliderChallenge()
            guard seq == requestSeq else { return }
            guard let loaded else {
                feedback = .off
                sliderToken = ""
                return
            }
            challenge = loaded
            bgImage = Self.decodeDataURL(loaded.backgroundImage)
            pieceImage = Self.decodeDataURL(loaded.pieceImage)
            feedback = initialFeedback
        } catch {
            guard seq == requestSeq else { return }
            feedback = .error
        }
    }

    @MainActor
    private func submit(challengeID: String, x: Int, durationMs: Int, trail: [YituoSliderPoint]) async {
        requestSeq += 1
        let seq = requestSeq
        feedback = .checking
        do {
            if let token = try await YituoAuth.verifySlider(challengeID: challengeID, x: x, durationMs: durationMs, trail: trail) {
                guard seq == requestSeq else { return }
                feedback = .verified
                sliderToken = token
                return
            }
        } catch {}
        guard seq == requestSeq else { return }
        await loadChallenge(initialFeedback: .failed)
    }
}

/// 易拓账号卡片：支持客户端内直接登录、注册与 GPT（gpt-codex）模型切换。
struct YituoAccountSection: View {
    enum FormMode: String, CaseIterable {
        case login = "登录"
        case register = "注册"
    }

    @ObservedObject var state: AppState
    @ObservedObject var controller: YituoAccountController
    @Environment(\.onboardingStatic) private var isStatic
    var compact: Bool = false

    @State private var mode: FormMode = .login
    @State private var username = ""
    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var twoFACode = ""
    @State private var sliderToken: String?
    @State private var sliderReloadID = UUID()

    init(state: AppState, compact: Bool = false) {
        self.state = state
        self.controller = state.yituoAccount
        self.compact = compact
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !compact || controller.isSignedIn {
                HStack {
                    Text(compact ? "当前账号" : "易拓账号").font(.system(.headline))
                    Spacer()
                    if controller.isSignedIn {
                        Label("已连接", systemImage: "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(.green)
                    }
                }
            }

            switch controller.phase {
            case .signedOut, .submitting:
                authForm
            case .twoFA(let flowToken):
                twoFAForm(flowToken: flowToken)
            case .signedIn(let user):
                signedInContent(user: user)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(compact ? 16 : 4)
        .background(compact ? RoundedRectangle(cornerRadius: 14).fill(OB.card) : nil)
        .overlay(compact ? RoundedRectangle(cornerRadius: 14).stroke(OB.line, lineWidth: 1) : nil)
        .task {
            if !isStatic, !state.quietSessions, controller.isSignedIn, controller.models.isEmpty, !controller.loadingModels {
                await controller.refreshModels(state: state)
            }
        }
    }

    private var authForm: some View {
        let busy = controller.isSubmitting
        return VStack(alignment: .leading, spacing: 10) {
            OBSegments(
                label: "账号操作",
                options: [(FormMode.login, "登录"), (FormMode.register, "注册")],
                selection: Binding(
                    get: { mode },
                    set: { next in
                        guard !busy, next != mode else { return }
                        mode = next
                        controller.authError = nil
                        password = ""
                        confirmPassword = ""
                        sliderToken = nil
                        sliderReloadID = UUID()
                    }
                )
            )

            if isStatic {
                OBFieldLook(text: "易拓用户名", placeholder: true).frame(maxWidth: 300)
                OBFieldLook(text: "密码", placeholder: true).frame(maxWidth: 300)
            } else {
                TextField("易拓用户名", text: $username)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 300)
                    .disabled(busy)
                SecureField("密码", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 300)
                    .disabled(busy)
                    .onSubmit { if mode == .login { submitForm() } }
                if mode == .register {
                    SecureField("确认密码", text: $confirmPassword)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 300)
                        .disabled(busy)
                    YituoSliderCaptchaView(sliderToken: $sliderToken)
                        .id(sliderReloadID)
                }
            }

            if let err = controller.authError {
                Text(err).font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button(action: submitForm) {
                    if case .submitting(let tip) = controller.phase {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(tip)
                        }
                    } else {
                        Text(mode == .login ? "登录" : "注册并登录")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
            }
        }
    }

    private func twoFAForm(flowToken: String) -> some View {
        let busy = controller.isSubmitting
        return VStack(alignment: .leading, spacing: 10) {
            Text("请输入六位验证码或备用码").font(.callout).foregroundStyle(.secondary)
            TextField("验证码", text: $twoFACode)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 220)
                .disabled(busy)
                .onSubmit {
                    controller.verifyTwoFA(flowToken: flowToken, code: twoFACode, state: state)
                }
            if let err = controller.authError {
                Text(err).font(.callout).foregroundStyle(.red)
            }
            HStack(spacing: 10) {
                Button("验证并登录") {
                    controller.verifyTwoFA(flowToken: flowToken, code: twoFACode, state: state)
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy || twoFACode.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("返回") {
                    twoFACode = ""
                    controller.backToSignIn()
                }
                .disabled(busy)
            }
        }
    }

    private func signedInContent(user: YituoUserProfile) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(user.displayName).font(.body.weight(.semibold))
                Text("GPT · \(YituoConfig.defaultGroup)")
                    .font(.caption.monospaced())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                Spacer()
                Button("退出登录") {
                    username = ""
                    password = ""
                    confirmPassword = ""
                    controller.signOut(state: state)
                }
            }

            if !controller.models.isEmpty {
                HStack(spacing: 8) {
                    Picker("模型", selection: Binding(
                        get: { state.model.isEmpty ? (controller.models.first?.id ?? YituoConfig.defaultModel) : state.model },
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
            } else if isStatic {
                HStack(spacing: 8) {
                    Text("模型").font(.callout).foregroundStyle(.secondary)
                    OBFieldLook(text: state.model.isEmpty ? YituoConfig.defaultModel : state.model, mono: true, menu: true)
                        .frame(width: 200)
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
    }

    private func submitForm() {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, !password.isEmpty else {
            controller.authError = "请输入用户名和密码。"
            return
        }
        if mode == .login {
            controller.login(username: user, password: password, state: state)
            return
        }
        guard password == confirmPassword else {
            controller.authError = "两次输入的密码不一致。"
            return
        }
        guard let token = sliderToken else {
            controller.authError = "请先向右拖动滑块完成安全验证。"
            return
        }
        controller.register(username: user, password: password, sliderToken: token, state: state) {
            sliderToken = nil
            sliderReloadID = UUID()
        }
    }
}
