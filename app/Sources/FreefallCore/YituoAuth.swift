import Foundation

/// 易拓 AI（Yituo）桌面端接入常量与安全边界。
/// 直接注册/登录易拓账号，领取用户 gpt-codex 分组 GPT 令牌（禁用 Claude）。
public enum YituoConfig {
    public static let origin = "https://www.yituohub.si"
    public static let baseURL = "https://www.yituohub.si/v1"
    public static let appID = "yituo-lingkong"
    public static let appName = "易拓·灵控"
    public static let keyAccount = "YITUO_API_KEY"
    public static let providerName = "Yituo"
    public static let bundleID = "ai.yituo.lingkong"
    public static let defaultGroup = "gpt-codex"
    public static let defaultModel = "gpt-6.1-sol"
    public static let requestTimeout: TimeInterval = 15
}

public struct YituoUserProfile: Codable, Equatable, Sendable {
    public let id: Int
    public let username: String
    public let displayName: String

    public init(id: Int, username: String, displayName: String) {
        self.id = id
        self.username = username
        self.displayName = displayName
    }
}

public struct YituoGrant: Equatable, Sendable {
    public let apiKey: String
    public let baseURL: String
    public let group: String
    public let recommendedModel: String
    public let appID: String
    public let user: YituoUserProfile

    public init(
        apiKey: String,
        baseURL: String,
        group: String,
        recommendedModel: String,
        appID: String,
        user: YituoUserProfile
    ) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.group = group
        self.recommendedModel = recommendedModel
        self.appID = appID
        self.user = user
    }
}

public struct YituoTwoFAChallenge: Equatable, Sendable {
    public let flowToken: String
    public let expiresAt: Int

    public init(flowToken: String, expiresAt: Int) {
        self.flowToken = flowToken
        self.expiresAt = expiresAt
    }
}

public enum YituoLoginOutcome: Equatable, Sendable {
    case granted(YituoGrant)
    case requiresTwoFA(YituoTwoFAChallenge)
}

public struct YituoSliderChallenge: Equatable, Sendable {
    public let challengeID: String
    public let width: Int
    public let height: Int
    public let pieceWidth: Int
    public let pieceHeight: Int
    public let pieceY: Int
    public let backgroundImage: String
    public let pieceImage: String
    public let expiresAt: Int

    public init(
        challengeID: String,
        width: Int,
        height: Int,
        pieceWidth: Int,
        pieceHeight: Int,
        pieceY: Int,
        backgroundImage: String,
        pieceImage: String,
        expiresAt: Int
    ) {
        self.challengeID = challengeID
        self.width = width
        self.height = height
        self.pieceWidth = pieceWidth
        self.pieceHeight = pieceHeight
        self.pieceY = pieceY
        self.backgroundImage = backgroundImage
        self.pieceImage = pieceImage
        self.expiresAt = expiresAt
    }
}

public struct YituoSliderPoint: Equatable, Sendable {
    public let x: Int
    public let y: Int
    public let t: Int

    public init(x: Int, y: Int, t: Int) {
        self.x = x
        self.y = y
        self.t = t
    }
}

public struct YituoAuthError: Error, Equatable, Sendable, LocalizedError {
    public let code: String
    public let message: String
    public let retryAfter: TimeInterval?

    public init(code: String, message: String, retryAfter: TimeInterval? = nil) {
        self.code = code
        self.message = message
        self.retryAfter = retryAfter
    }

    public var errorDescription: String? { message }
}

public struct YituoModelOption: Equatable, Sendable, Identifiable {
    public let id: String
    public let ownedBy: String

    public init(id: String, ownedBy: String = "") {
        self.id = id
        self.ownedBy = ownedBy
    }
}

public enum YituoModelError: Error, Equatable, Sendable, LocalizedError {
    case unauthorized
    case invalidAddress
    case httpStatus(Int)
    case invalidResponse
    case network

    public var errorDescription: String? {
        switch self {
        case .unauthorized: return "易拓登录已失效，请重新登录。"
        case .invalidAddress: return "易拓接口地址校验失败。"
        case .httpStatus(let code): return "获取模型列表失败（HTTP \(code)）。"
        case .invalidResponse: return "模型列表格式异常。"
        case .network: return "无法连接易拓服务器，请检查网络。"
        }
    }
}

/// 易拓直接注册/登录与 gpt-codex 令牌领取纯逻辑模块（无 UI 依赖，支持 Mock 注入单测）。
public enum YituoAuth {
    public typealias SendRequest = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    /// 默认网络发送器：无持久化 Cookie/缓存、15 秒超时、严格禁止重定向。
    public static func defaultSend(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = YituoConfig.requestTimeout
        config.timeoutIntervalForResource = YituoConfig.requestTimeout
        let delegate = NoRedirectDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw YituoAuthError(code: "invalid_response", message: "服务响应无效。")
        }
        return (data, http)
    }

    static func validateOrigin(_ urlString: String, expectedOrigin: String) throws {
        guard let actual = URLComponents(string: urlString),
              let expected = URLComponents(string: expectedOrigin),
              actual.scheme?.lowercased() == expected.scheme?.lowercased(),
              actual.host?.lowercased() == expected.host?.lowercased(),
              actual.port == expected.port,
              actual.user == nil,
              actual.password == nil,
              actual.fragment == nil
        else {
            throw YituoAuthError(code: "invalid_origin", message: "易拓地址校验失败。")
        }
    }

    private static func makeRequest(
        origin: String,
        path: String,
        method: String = "GET",
        body: Any? = nil,
        headers: [String: String] = [:]
    ) throws -> URLRequest {
        let cleanOrigin = origin.hasSuffix("/") ? String(origin.dropLast()) : origin
        try validateOrigin(cleanOrigin, expectedOrigin: YituoConfig.origin)
        guard let url = URL(string: "\(cleanOrigin)\(path)") else {
            throw YituoAuthError(code: "invalid_request", message: "易拓接口路径无效。")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = YituoConfig.requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN", forHTTPHeaderField: "Accept-Language")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        return request
    }

    private static func parseJSON(data: Data, response: HTTPURLResponse) throws -> [String: Any] {
        if response.statusCode == 429 {
            let retry = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            throw YituoAuthError(code: "rate_limited", message: "请求过于频繁，请稍后再试。", retryAfter: retry)
        }
        let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200...299).contains(response.statusCode) else {
            let msg = (parsed?["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw YituoAuthError(
                code: "http_error",
                message: (msg?.isEmpty == false ? msg! : "易拓服务返回异常状态（HTTP \(response.statusCode)）。")
            )
        }
        guard let parsed else {
            throw YituoAuthError(code: "invalid_response", message: "易拓服务返回了无法解析的响应。")
        }
        return parsed
    }

    private static func perform(
        _ request: URLRequest,
        send: @escaping SendRequest
    ) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await send(request)
        } catch let err as YituoAuthError {
            throw err
        } catch {
            throw YituoAuthError(code: "network_error", message: "无法连接易拓服务器，请检查网络后重试。")
        }
    }

    /// 拉取注册滑块拼图；返回 nil 表示站点当前未开启滑块验证。
    public static func fetchSliderChallenge(
        origin: String = YituoConfig.origin,
        send: @escaping SendRequest = { try await YituoAuth.defaultSend($0) }
    ) async throws -> YituoSliderChallenge? {
        let req = try makeRequest(origin: origin, path: "/api/user/slider-challenge")
        let (data, response) = try await perform(req, send: send)
        if response.statusCode == 404 {
            return nil
        }
        let json = try parseJSON(data: data, response: response)
        guard (json["success"] as? Bool) == true else {
            let msg = (json["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw YituoAuthError(code: "slider_failed", message: msg?.isEmpty == false ? msg! : "安全验证加载失败。")
        }
        guard let payload = json["data"] as? [String: Any],
              let cid = payload["challenge_id"] as? String,
              let width = payload["width"] as? Int,
              let height = payload["height"] as? Int,
              let pieceWidth = payload["piece_width"] as? Int,
              let pieceHeight = payload["piece_height"] as? Int,
              let pieceY = payload["piece_y"] as? Int,
              let bg = payload["background_image"] as? String,
              let piece = payload["piece_image"] as? String,
              let expiresAt = payload["expires_at"] as? Int,
              !cid.isEmpty, width > 0, height > 0
        else {
            throw YituoAuthError(code: "invalid_response", message: "滑块验证数据不完整。")
        }
        return YituoSliderChallenge(
            challengeID: cid,
            width: width,
            height: height,
            pieceWidth: pieceWidth,
            pieceHeight: pieceHeight,
            pieceY: pieceY,
            backgroundImage: bg,
            pieceImage: piece,
            expiresAt: expiresAt
        )
    }

    /// 校验用户手动拖动的滑块轨迹，通过时返回一次性 slider_token。
    public static func verifySlider(
        challengeID: String,
        x: Int,
        durationMs: Int,
        trail: [YituoSliderPoint],
        origin: String = YituoConfig.origin,
        send: @escaping SendRequest = { try await YituoAuth.defaultSend($0) }
    ) async throws -> String? {
        let trailPayload = trail.map { ["x": $0.x, "y": $0.y, "t": $0.t] }
        let body: [String: Any] = [
            "challenge_id": challengeID,
            "x": x,
            "duration_ms": durationMs,
            "trail": trailPayload,
        ]
        let req = try makeRequest(origin: origin, path: "/api/user/slider-verify", method: "POST", body: body)
        let (data, response) = try await perform(req, send: send)
        let json = try parseJSON(data: data, response: response)
        guard (json["success"] as? Bool) == true,
              let payload = json["data"] as? [String: Any],
              let token = (payload["slider_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else {
            return nil
        }
        return token
    }

    /// 使用刚登录成功的短期 access_token 领取用户的 gpt-codex 分组 GPT 令牌，并注销短期会话。
    private static func redeemCodexGPTGrant(
        accessToken: String,
        user: YituoUserProfile,
        origin: String,
        expectedBaseURL: String,
        send: @escaping SendRequest
    ) async throws -> YituoGrant {
        let cleanOrigin = origin.hasSuffix("/") ? String(origin.dropLast()) : origin
        let authHeaders = [
            "Authorization": "Bearer \(accessToken)",
            "New-Api-User": String(user.id),
            "Origin": cleanOrigin,
        ]

        func cleanupSession() async {
            if let logoutReq = try? makeRequest(origin: origin, path: "/api/user/auth/logout", method: "POST", headers: authHeaders) {
                _ = try? await send(logoutReq)
            }
        }

        do {
            let codeReq = try makeRequest(origin: origin, path: "/api/codex/setup-code", method: "POST", headers: authHeaders)
            let (codeData, codeResp) = try await perform(codeReq, send: send)
            let codeJSON = try parseJSON(data: codeData, response: codeResp)
            guard (codeJSON["success"] as? Bool) == true,
                  let codePayload = codeJSON["data"] as? [String: Any],
                  let code = (codePayload["code"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !code.isEmpty
            else {
                let msg = (codeJSON["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                throw YituoAuthError(code: "setup_failed", message: msg?.isEmpty == false ? msg! : "无法获取 GPT 令牌配置码。")
            }

            let setupReq = try makeRequest(origin: origin, path: "/api/codex/setup", method: "POST", body: ["code": code])
            let (setupData, setupResp) = try await perform(setupReq, send: send)
            let setupJSON = try parseJSON(data: setupData, response: setupResp)
            guard (setupJSON["success"] as? Bool) == true,
                  let setupPayload = setupJSON["data"] as? [String: Any],
                  let apiKey = (setupPayload["api_key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let rawBase = (setupPayload["base_url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !apiKey.isEmpty
            else {
                let msg = (setupJSON["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                throw YituoAuthError(code: "setup_failed", message: msg?.isEmpty == false ? msg! : "无法领取 gpt-codex 令牌。")
            }

            let cleanBase = rawBase.hasSuffix("/") ? String(rawBase.dropLast()) : rawBase
            let cleanExpected = expectedBaseURL.hasSuffix("/") ? String(expectedBaseURL.dropLast()) : expectedBaseURL
            guard cleanBase == cleanExpected else {
                throw YituoAuthError(code: "invalid_response", message: "返回的接口地址校验失败。")
            }
            let rawModel = (setupPayload["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let chosenModel = (!rawModel.isEmpty && YituoModelCatalog.supportsVision(modelID: rawModel))
                ? rawModel : YituoConfig.defaultModel

            await cleanupSession()
            return YituoGrant(
                apiKey: apiKey,
                baseURL: cleanBase,
                group: YituoConfig.defaultGroup,
                recommendedModel: chosenModel,
                appID: YituoConfig.appID,
                user: user
            )
        } catch {
            await cleanupSession()
            throw error
        }
    }

    private static func handleLoginJSON(
        _ json: [String: Any],
        origin: String,
        expectedBaseURL: String,
        send: @escaping SendRequest
    ) async throws -> YituoLoginOutcome {
        guard (json["success"] as? Bool) == true else {
            let msg = (json["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw YituoAuthError(code: "login_failed", message: msg?.isEmpty == false ? msg! : "用户名或密码错误。")
        }
        guard let payload = json["data"] as? [String: Any] else {
            throw YituoAuthError(code: "invalid_response", message: "登录响应缺少数据。")
        }
        if (payload["require_verification"] as? Bool) == true
            || (payload["flow_token"] as? String != nil && payload["access_token"] == nil) {
            guard let flowToken = (payload["flow_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !flowToken.isEmpty
            else {
                throw YituoAuthError(code: "invalid_response", message: "二步验证会话无效。")
            }
            let expires = payload["expires_at"] as? Int ?? 0
            return .requiresTwoFA(YituoTwoFAChallenge(flowToken: flowToken, expiresAt: expires))
        }

        guard let accessToken = (payload["access_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let userObj = payload["user"] as? [String: Any],
              let uid = userObj["id"] as? Int,
              let username = (userObj["username"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !accessToken.isEmpty, !username.isEmpty
        else {
            throw YituoAuthError(code: "invalid_response", message: "登录结果缺少凭据或用户信息。")
        }
        let displayName = ((userObj["display_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0 } ?? username
        let profile = YituoUserProfile(id: uid, username: username, displayName: displayName)
        let grant = try await redeemCodexGPTGrant(
            accessToken: accessToken,
            user: profile,
            origin: origin,
            expectedBaseURL: expectedBaseURL,
            send: send
        )
        return .granted(grant)
    }

    /// 用户名密码直接登录并领取用户 gpt-codex 分组 GPT 令牌。
    public static func login(
        username: String,
        password: String,
        origin: String = YituoConfig.origin,
        expectedBaseURL: String = YituoConfig.baseURL,
        send: @escaping SendRequest = { try await YituoAuth.defaultSend($0) }
    ) async throws -> YituoLoginOutcome {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, !password.isEmpty else {
            throw YituoAuthError(code: "invalid_params", message: "请输入用户名和密码。")
        }
        let req = try makeRequest(
            origin: origin,
            path: "/api/user/login",
            method: "POST",
            body: ["username": user, "password": password]
        )
        let (data, response) = try await perform(req, send: send)
        let json = try parseJSON(data: data, response: response)
        return try await handleLoginJSON(json, origin: origin, expectedBaseURL: expectedBaseURL, send: send)
    }

    /// 完成登录二步验证（TOTP / 备用码）并领取 gpt-codex 令牌。
    public static func verifyTwoFA(
        flowToken: String,
        code: String,
        origin: String = YituoConfig.origin,
        expectedBaseURL: String = YituoConfig.baseURL,
        send: @escaping SendRequest = { try await YituoAuth.defaultSend($0) }
    ) async throws -> YituoGrant {
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !flowToken.isEmpty, !trimmedCode.isEmpty else {
            throw YituoAuthError(code: "invalid_params", message: "请输入验证码。")
        }
        let req = try makeRequest(
            origin: origin,
            path: "/api/user/login/verify",
            method: "POST",
            body: ["flow_token": flowToken, "method": "2fa", "code": trimmedCode]
        )
        let (data, response) = try await perform(req, send: send)
        let json = try parseJSON(data: data, response: response)
        let outcome = try await handleLoginJSON(json, origin: origin, expectedBaseURL: expectedBaseURL, send: send)
        guard case .granted(let grant) = outcome else {
            throw YituoAuthError(code: "invalid_response", message: "验证码校验未完成。")
        }
        return grant
    }

    /// 注册易拓新账号并自动登录，直接领取 gpt-codex 分组 GPT 令牌。
    public static func register(
        username: String,
        password: String,
        sliderToken: String,
        origin: String = YituoConfig.origin,
        expectedBaseURL: String = YituoConfig.baseURL,
        send: @escaping SendRequest = { try await YituoAuth.defaultSend($0) }
    ) async throws -> YituoGrant {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, !password.isEmpty else {
            throw YituoAuthError(code: "invalid_params", message: "请输入用户名和密码。")
        }
        var headers: [String: String] = [:]
        if !sliderToken.isEmpty {
            headers["X-Slider-Token"] = sliderToken
        }
        let req = try makeRequest(
            origin: origin,
            path: "/api/user/register",
            method: "POST",
            body: ["username": user, "password": password],
            headers: headers
        )
        let (data, response) = try await perform(req, send: send)
        let json = try parseJSON(data: data, response: response)
        guard (json["success"] as? Bool) == true else {
            let msg = (json["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw YituoAuthError(code: "register_failed", message: msg?.isEmpty == false ? msg! : "注册失败，请检查账号信息。")
        }
        let outcome = try await login(
            username: user,
            password: password,
            origin: origin,
            expectedBaseURL: expectedBaseURL,
            send: send
        )
        guard case .granted(let grant) = outcome else {
            throw YituoAuthError(code: "invalid_response", message: "注册成功，请返回登录。")
        }
        return grant
    }
}

/// 易拓 /v1/models 模型目录获取与纯 GPT（gpt-codex）看屏视觉模型筛选（彻底禁止 Claude）。
public enum YituoModelCatalog {
    private static let forbiddenNeedles = [
        "claude", "anthropic",
    ]

    private static let nonVisionNeedles = [
        "gpt-image", "dall-e", "imagen", "flux", "midjourney", "mj_", "suno",
        "veo", "kling", "sora", "jimeng", "hailuo", "vidu",
        "whisper", "tts", "transcribe", "speech", "audio",
        "embedding", "embed", "bge-", "rerank", "moderation",
        "codex-auto-review",
    ]

    private static let gptVisionPrefixes = [
        "gpt-4o", "gpt-4.1", "gpt-4.5", "gpt-5", "gpt-6", "chatgpt-4o",
    ]

    public static func supportsVision(modelID: String, ownedBy: String = "") -> Bool {
        let lower = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let owner = ownedBy.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if owner == "anthropic" || owner == "claude" { return false }
        if forbiddenNeedles.contains(where: { lower.contains($0) }) { return false }
        if nonVisionNeedles.contains(where: { lower.contains($0) }) { return false }
        let bare = lower.hasPrefix("openai/") ? String(lower.dropFirst("openai/".count)) : lower
        return gptVisionPrefixes.contains(where: { bare.hasPrefix($0) })
    }

    private static func rank(_ id: String, preferred: String) -> (Int, String) {
        let lower = id.lowercased()
        let pref = preferred.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !pref.isEmpty && lower == pref { return (0, lower) }
        if lower == "gpt-6.1-sol" { return (1, lower) }
        if lower == "gpt-6-sol" { return (2, lower) }
        if lower.hasPrefix("gpt-6.") && (lower.contains("sol") || lower.contains("terra") || lower.contains("luna")) { return (3, lower) }
        if lower.hasPrefix("gpt-6") { return (4, lower) }
        if lower.hasPrefix("gpt-5.6-") { return (5, lower) }
        if lower.hasPrefix("gpt-5") { return (6, lower) }
        return (7, lower)
    }

    /// 过滤并排序 /v1/models 中的可用 gpt-codex GPT 看屏视觉模型（0 Claude）。
    public static func filterVisionModels(
        _ raw: [YituoModelOption],
        preferred: String = YituoConfig.defaultModel
    ) -> [YituoModelOption] {
        var seen = Set<String>()
        var out: [YituoModelOption] = []
        for item in raw {
            let id = item.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !seen.contains(id), supportsVision(modelID: id, ownedBy: item.ownedBy) else { continue }
            seen.insert(id)
            out.append(YituoModelOption(id: id, ownedBy: item.ownedBy))
        }
        return out.sorted { rank($0.id, preferred: preferred) < rank($1.id, preferred: preferred) }
    }

    /// 拉取易拓 /v1/models；HTTP 401 返回 .unauthorized 以便清理失效本地密钥。
    public static func fetchModels(
        apiKey: String,
        preferred: String = YituoConfig.defaultModel,
        baseURL: String = YituoConfig.baseURL,
        send: @escaping YituoAuth.SendRequest = { try await YituoAuth.defaultSend($0) }
    ) async throws -> [YituoModelOption] {
        let cleanBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanBase == YituoConfig.baseURL,
              let url = URL(string: "\(cleanBase)/models")
        else {
            throw YituoModelError.invalidAddress
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = YituoConfig.requestTimeout
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await send(request)
        } catch {
            throw YituoModelError.network
        }

        if response.statusCode == 401 {
            throw YituoModelError.unauthorized
        }
        guard (200...299).contains(response.statusCode) else {
            throw YituoModelError.httpStatus(response.statusCode)
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = obj["data"] as? [[String: Any]]
        else {
            throw YituoModelError.invalidResponse
        }
        let parsed = rows.compactMap { row -> YituoModelOption? in
            guard let id = row["id"] as? String, !id.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            let owner = row["owned_by"] as? String ?? ""
            return YituoModelOption(id: id.trimmingCharacters(in: .whitespaces), ownedBy: owner)
        }
        return filterVisionModels(parsed, preferred: preferred)
    }
}
