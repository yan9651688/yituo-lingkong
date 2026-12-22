import Foundation

/// 易拓 AI（Yituo）桌面端接入常量与安全边界。
/// 严格遵循 YITUO_APP_AUTH_AGENT.md（RFC 8628 设备授权）。
public enum YituoConfig {
    public static let origin = "https://www.yituohub.si"
    public static let baseURL = "https://www.yituohub.si/v1"
    public static let appID = "yituo-lingkong"
    public static let appName = "易拓·灵控"
    public static let keyAccount = "YITUO_API_KEY"
    public static let providerName = "Yituo"
    public static let bundleID = "ai.yituo.lingkong"
    /// 推广邀请链接（空串表示未启用推广邀请，严禁使用占位符）。
    public static let inviteURL = ""
    public static let requestTimeout: TimeInterval = 15
    public static let minPollInterval = 5
    public static let maxConsecutiveNetworkFailures = 3
}

public struct YituoDeviceStart: Equatable, Sendable {
    public let deviceCode: String
    public let userCode: String
    public let verificationURI: String
    public let verificationURIComplete: String
    public let expiresIn: Int
    public let interval: Int

    public init(
        deviceCode: String,
        userCode: String,
        verificationURI: String,
        verificationURIComplete: String,
        expiresIn: Int,
        interval: Int
    ) {
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationURI = verificationURI
        self.verificationURIComplete = verificationURIComplete
        self.expiresIn = expiresIn
        self.interval = interval
    }
}

public struct YituoBrowserLinks: Equatable, Sendable {
    public let login: URL
    public let register: URL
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
    public let appID: String
    public let user: YituoUserProfile

    public init(apiKey: String, baseURL: String, group: String, appID: String, user: YituoUserProfile) {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.group = group
        self.appID = appID
        self.user = user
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

public enum YituoPollOutcome: Equatable, Sendable {
    case granted(YituoGrant)
    case pending(interval: Int)
    case slowDown(interval: Int)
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
        case .unauthorized: return "易拓授权已失效，请重新登录。"
        case .invalidAddress: return "易拓接口地址校验失败。"
        case .httpStatus(let code): return "获取模型列表失败（HTTP \(code)）。"
        case .invalidResponse: return "模型列表格式异常。"
        case .network: return "无法连接易拓服务器，请检查网络。"
        }
    }
}

/// 易拓设备授权与模型目录纯逻辑模块（不依赖 UI，支持 URLSession / Mock 注入全离线单测）。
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

    /// 校验 URL 严格属于预期 origin，不含 user/password/fragment。
    static func validateOrigin(_ urlString: String, expectedOrigin: String) throws -> URLComponents {
        guard let actual = URLComponents(string: urlString),
              let expected = URLComponents(string: expectedOrigin),
              actual.scheme?.lowercased() == expected.scheme?.lowercased(),
              actual.host?.lowercased() == expected.host?.lowercased(),
              actual.port == expected.port,
              actual.user == nil,
              actual.password == nil,
              actual.fragment == nil
        else {
            throw YituoAuthError(code: "invalid_response", message: "授权地址校验失败。")
        }
        return actual
    }

    /// 按 YITUO_APP_AUTH_AGENT.md §4.3 构造同时携带顶层 aff 与单次编码 redirect 的登录/注册入口。
    public static func buildBrowserLinks(
        device: YituoDeviceStart,
        inviteURL: String = YituoConfig.inviteURL,
        origin: String = YituoConfig.origin
    ) throws -> YituoBrowserLinks {
        let consent = try validateOrigin(device.verificationURIComplete, expectedOrigin: origin)
        let codeItems = (consent.queryItems ?? []).filter { $0.name == "code" }
        guard consent.path == "/app-authorize",
              !device.userCode.isEmpty,
              codeItems.count == 1,
              codeItems[0].value == device.userCode
        else {
            throw YituoAuthError(code: "invalid_response", message: "授权地址校验失败。")
        }

        var aff = ""
        let trimmedInvite = inviteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedInvite.isEmpty {
            let invite = try validateOrigin(trimmedInvite, expectedOrigin: origin)
            let affItems = (invite.queryItems ?? []).filter { $0.name == "aff" }
            guard invite.path == "/sign-up",
                  affItems.count == 1,
                  let value = affItems[0].value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty
            else {
                throw YituoAuthError(code: "invalid_invite", message: "请使用易拓账号中复制的完整邀请链接。")
            }
            aff = value
        }

        var redirectComp = URLComponents()
        redirectComp.path = "/app-authorize"
        redirectComp.queryItems = [URLQueryItem(name: "code", value: device.userCode)]
        guard let redirectRelative = redirectComp.string else {
            throw YituoAuthError(code: "invalid_response", message: "无法构造授权回跳地址。")
        }

        func makeEntry(_ path: String) throws -> URL {
            guard var comp = URLComponents(string: origin) else {
                throw YituoAuthError(code: "invalid_response", message: "易拓站点地址无效。")
            }
            comp.path = path
            var items: [URLQueryItem] = []
            if !aff.isEmpty {
                items.append(URLQueryItem(name: "aff", value: aff))
            }
            items.append(URLQueryItem(name: "redirect", value: redirectRelative))
            comp.queryItems = items
            guard let url = comp.url else {
                throw YituoAuthError(code: "invalid_response", message: "无法构造登录入口地址。")
            }
            return url
        }

        return YituoBrowserLinks(
            login: try makeEntry("/sign-in"),
            register: try makeEntry("/sign-up")
        )
    }

    private static func parseJSON(data: Data, response: HTTPURLResponse) throws -> [String: Any] {
        if response.statusCode == 429 {
            let retry = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            throw YituoAuthError(code: "rate_limited", message: "请求过于频繁，请稍后再试。", retryAfter: retry)
        }
        if response.statusCode == 404 {
            throw YituoAuthError(code: "not_found", message: "易拓应用授权接口暂不可用（HTTP 404）。")
        }
        guard (200...299).contains(response.statusCode) else {
            throw YituoAuthError(code: "http_error", message: "易拓服务返回异常状态（HTTP \(response.statusCode)）。")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw YituoAuthError(code: "invalid_response", message: "易拓服务返回了无法解析的响应。")
        }
        return obj
    }

    /// 接口一：POST /api/app-auth/device
    public static func startDevice(
        appID: String = YituoConfig.appID,
        appName: String = YituoConfig.appName,
        group: String = "",
        origin: String = YituoConfig.origin,
        send: @escaping SendRequest = { try await YituoAuth.defaultSend($0) }
    ) async throws -> YituoDeviceStart {
        guard let url = URL(string: "\(origin)/api/app-auth/device") else {
            throw YituoAuthError(code: "invalid_request", message: "易拓地址无效。")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = YituoConfig.requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let body: [String: String] = ["app_id": appID, "app_name": appName, "group": group]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await send(request)
        } catch let err as YituoAuthError {
            throw err
        } catch {
            throw YituoAuthError(code: "network_error", message: "无法连接易拓服务器，请检查网络后重试。")
        }

        let json = try parseJSON(data: data, response: response)
        guard (json["success"] as? Bool) == true else {
            let msg = (json["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw YituoAuthError(code: "device_failed", message: (msg?.isEmpty == false ? msg! : "无法发起登录。"))
        }
        guard let payload = json["data"] as? [String: Any],
              let deviceCode = (payload["device_code"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let userCode = (payload["user_code"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let verificationURI = (payload["verification_uri"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let verificationComplete = (payload["verification_uri_complete"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let expiresIn = payload["expires_in"] as? Int,
              let interval = payload["interval"] as? Int,
              !deviceCode.isEmpty, !userCode.isEmpty, expiresIn > 0, interval >= YituoConfig.minPollInterval
        else {
            throw YituoAuthError(code: "invalid_response", message: "授权响应字段不完整。")
        }

        _ = try validateOrigin(verificationURI, expectedOrigin: origin)
        _ = try validateOrigin(verificationComplete, expectedOrigin: origin)

        return YituoDeviceStart(
            deviceCode: deviceCode,
            userCode: userCode,
            verificationURI: verificationURI,
            verificationURIComplete: verificationComplete,
            expiresIn: expiresIn,
            interval: max(YituoConfig.minPollInterval, interval)
        )
    }

    private static func terminalMessage(code: String, serverMessage: String?) -> String {
        switch code {
        case "access_denied": return "你拒绝了授权，或账号不可用。"
        case "expired_token": return "授权已过期，请重新登录。"
        case "invalid_grant": return "授权无效或已领取，请重新登录。"
        case "token_limit": return "令牌数量已达上限，请到易拓官网删除不用的令牌后重试。"
        case "token_disabled": return "应用令牌已被停用，请到易拓官网检查。"
        default:
            let msg = serverMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return msg.isEmpty ? "登录失败，请稍后重试。" : msg
        }
    }

    /// 接口二单次轮询：POST /api/app-auth/token
    public static func pollOnce(
        deviceCode: String,
        currentInterval: Int,
        appID: String = YituoConfig.appID,
        origin: String = YituoConfig.origin,
        expectedBaseURL: String = YituoConfig.baseURL,
        send: @escaping SendRequest = { try await YituoAuth.defaultSend($0) }
    ) async throws -> YituoPollOutcome {
        guard let url = URL(string: "\(origin)/api/app-auth/token") else {
            throw YituoAuthError(code: "invalid_request", message: "易拓地址无效。")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = YituoConfig.requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["device_code": deviceCode])

        let (data, response) = try await send(request)
        let json = try parseJSON(data: data, response: response)

        if (json["success"] as? Bool) == true {
            guard let payload = json["data"] as? [String: Any],
                  let apiKey = (payload["api_key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let rawBase = (payload["base_url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let returnedAppID = (payload["app_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let userObj = payload["user"] as? [String: Any],
                  let uid = userObj["id"] as? Int,
                  let username = (userObj["username"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !apiKey.isEmpty,
                  !username.isEmpty
            else {
                throw YituoAuthError(code: "invalid_response", message: "授权结果字段不完整。")
            }
            let cleanBase = rawBase.hasSuffix("/") ? String(rawBase.dropLast()) : rawBase
            let cleanExpected = expectedBaseURL.hasSuffix("/") ? String(expectedBaseURL.dropLast()) : expectedBaseURL
            guard cleanBase == cleanExpected, returnedAppID == appID else {
                throw YituoAuthError(code: "invalid_response", message: "授权结果域名或应用标识校验失败。")
            }
            let displayName = ((userObj["display_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines))
                .flatMap { $0.isEmpty ? nil : $0 } ?? username
            let group = (payload["group"] as? String) ?? ""
            return .granted(
                YituoGrant(
                    apiKey: apiKey,
                    baseURL: cleanBase,
                    group: group,
                    appID: returnedAppID,
                    user: YituoUserProfile(id: uid, username: username, displayName: displayName)
                )
            )
        }

        let errCode = (json["error"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
        if errCode == "authorization_pending" {
            let next = max(YituoConfig.minPollInterval, (json["interval"] as? Int) ?? currentInterval)
            return .pending(interval: next)
        }
        if errCode == "slow_down" {
            let fallback = min(30, currentInterval + 5)
            let next = max(YituoConfig.minPollInterval, (json["interval"] as? Int) ?? fallback)
            return .slowDown(interval: next)
        }
        throw YituoAuthError(
            code: errCode,
            message: terminalMessage(code: errCode, serverMessage: json["message"] as? String)
        )
    }

    /// 完整串行轮询器：先等待 interval 秒、单循环串行、连续 3 次网络错误停止、支持 Task.cancel 与总截止时间。
    public static func pollUntilGranted(
        device: YituoDeviceStart,
        appID: String = YituoConfig.appID,
        origin: String = YituoConfig.origin,
        expectedBaseURL: String = YituoConfig.baseURL,
        startedAt: Date = Date(),
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        },
        send: @escaping SendRequest = { try await YituoAuth.defaultSend($0) }
    ) async throws -> YituoGrant {
        let deadline = startedAt.addingTimeInterval(TimeInterval(device.expiresIn))
        var interval = max(YituoConfig.minPollInterval, device.interval)
        var networkFailures = 0

        while true {
            try Task.checkCancellation()
            let remaining = deadline.timeIntervalSince(now())
            guard remaining > 0 else {
                throw YituoAuthError(code: "expired_token", message: "授权已过期，请重新登录。")
            }

            try await sleep(min(TimeInterval(interval), remaining))
            try Task.checkCancellation()

            guard deadline.timeIntervalSince(now()) > 0 else {
                throw YituoAuthError(code: "expired_token", message: "授权已过期，请重新登录。")
            }

            do {
                let outcome = try await pollOnce(
                    deviceCode: device.deviceCode,
                    currentInterval: interval,
                    appID: appID,
                    origin: origin,
                    expectedBaseURL: expectedBaseURL,
                    send: send
                )
                networkFailures = 0
                switch outcome {
                case .granted(let grant):
                    return grant
                case .pending(let next):
                    interval = next
                case .slowDown(let next):
                    interval = next
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let err as YituoAuthError {
                throw err
            } catch {
                networkFailures += 1
                if networkFailures >= YituoConfig.maxConsecutiveNetworkFailures {
                    throw YituoAuthError(code: "network_error", message: "连续多次连接易拓失败，请检查网络后重新登录。")
                }
            }
        }
    }
}

/// 易拓 /v1/models 模型目录获取与看屏视觉模型筛选。
public enum YituoModelCatalog {
    private static let nonVisionNeedles = [
        "gpt-image", "dall-e", "imagen", "flux", "midjourney", "mj_", "suno",
        "veo", "kling", "sora", "jimeng", "hailuo", "vidu",
        "whisper", "tts", "transcribe", "speech", "audio",
        "embedding", "embed", "bge-", "rerank", "moderation",
        "deepseek-reasoner", "deepseek-r1", "deepseek-v4-pro",
    ]

    private static let visionNeedles = [
        "claude", "gemini", "gpt-4o", "gpt-4.1", "gpt-4.5", "gpt-5", "gpt-6",
        "chatgpt-4o", "codex", "qwen3-vl", "qwen2.5-vl", "qwen2.5vl", "qwen3.5",
        "holo", "glm-4v", "glm-4.5v", "grok-4", "deepseek-flash", "vision", "omni", "llava",
    ]

    public static func supportsVision(modelID: String) -> Bool {
        let lower = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if nonVisionNeedles.contains(where: { lower.contains($0) }) { return false }
        return visionNeedles.contains(where: { lower.contains($0) })
    }

    private static func rank(_ id: String) -> (Int, String) {
        let lower = id.lowercased()
        if lower.contains("claude") && (lower.contains("haiku") || lower.contains("sonnet")) { return (0, lower) }
        if lower.contains("gemini") && lower.contains("flash") { return (1, lower) }
        if lower.contains("gpt-5") || lower.contains("gpt-4o") || lower.contains("gpt-4.1") { return (2, lower) }
        if lower.contains("claude") || lower.contains("gemini") { return (3, lower) }
        return (4, lower)
    }

    /// 过滤并排序 /v1/models 中的可用看屏视觉模型。
    public static func filterVisionModels(_ raw: [YituoModelOption]) -> [YituoModelOption] {
        var seen = Set<String>()
        var out: [YituoModelOption] = []
        for item in raw {
            let id = item.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !seen.contains(id), supportsVision(modelID: id) else { continue }
            seen.insert(id)
            out.append(YituoModelOption(id: id, ownedBy: item.ownedBy))
        }
        return out.sorted { rank($0.id) < rank($1.id) }
    }

    /// 拉取易拓 /v1/models；HTTP 401 返回 .unauthorized 以便清理失效本地密钥。
    public static func fetchModels(
        apiKey: String,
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
        return filterVisionModels(parsed)
    }
}
