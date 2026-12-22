import Foundation
import Testing
@testable import FreefallCore

@Suite struct YituoAuthTests {
    private static func httpJSON(_ status: Int, _ obj: Any, headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
        let resp = HTTPURLResponse(
            url: URL(string: YituoConfig.origin)!,
            statusCode: status,
            httpVersion: nil,
            headerFields: headers
        )!
        return (data, resp)
    }

    @Test func directLoginRedeemsCodexGPTKeyAndLogsOutSession() async throws {
        actor Tracker {
            var paths: [String] = []
            func add(_ p: String) { paths.append(p) }
        }
        let tracker = Tracker()

        let outcome = try await YituoAuth.login(
            username: "alice",
            password: "pw",
            send: { req in
                let path = req.url?.path ?? ""
                await tracker.add(path)
                switch path {
                case "/api/user/login":
                    return Self.httpJSON(200, [
                        "success": true,
                        "data": [
                            "access_token": "temp-token",
                            "user": ["id": 7, "username": "alice", "display_name": "Alice"],
                        ],
                    ])
                case "/api/codex/setup-code":
                    #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer temp-token")
                    #expect(req.value(forHTTPHeaderField: "New-Api-User") == "7")
                    return Self.httpJSON(200, ["success": true, "data": ["code": "setup-123"]])
                case "/api/codex/setup":
                    return Self.httpJSON(200, [
                        "success": true,
                        "data": [
                            "api_key": "sk-yituo-gpt-codex-key",
                            "base_url": YituoConfig.baseURL,
                            "model": "gpt-6.1-sol",
                        ],
                    ])
                case "/api/user/auth/logout":
                    return Self.httpJSON(200, ["success": true])
                default:
                    Issue.record("unexpected path \(path)")
                    return Self.httpJSON(404, ["success": false])
                }
            }
        )

        guard case .granted(let grant) = outcome else {
            Issue.record("expected granted outcome")
            return
        }
        #expect(grant.apiKey == "sk-yituo-gpt-codex-key")
        #expect(grant.group == "gpt-codex")
        #expect(grant.recommendedModel == "gpt-6.1-sol")
        #expect(grant.user.displayName == "Alice")
        #expect(await tracker.paths == [
            "/api/user/login",
            "/api/codex/setup-code",
            "/api/codex/setup",
            "/api/user/auth/logout",
        ])
    }

    @Test func loginSupportsTwoFAAndRegisterCarriesSliderToken() async throws {
        let twoFA = try await YituoAuth.login(
            username: "bob",
            password: "pw",
            send: { _ in
                Self.httpJSON(200, [
                    "success": true,
                    "data": ["require_verification": true, "flow_token": "f-1", "expires_at": 999],
                ])
            }
        )
        #expect(twoFA == .requiresTwoFA(YituoTwoFAChallenge(flowToken: "f-1", expiresAt: 999)))

        actor HeaderBox {
            var token: String?
            func set(_ v: String?) { token = v }
        }
        let box = HeaderBox()
        let regGrant = try await YituoAuth.register(
            username: "newuser",
            password: "pw",
            sliderToken: "proof-xyz",
            send: { req in
                switch req.url?.path ?? "" {
                case "/api/user/register":
                    await box.set(req.value(forHTTPHeaderField: "X-Slider-Token"))
                    return Self.httpJSON(200, ["success": true, "message": ""])
                case "/api/user/login":
                    return Self.httpJSON(200, [
                        "success": true,
                        "data": [
                            "access_token": "tok2",
                            "user": ["id": 9, "username": "newuser", "display_name": "newuser"],
                        ],
                    ])
                case "/api/codex/setup-code":
                    return Self.httpJSON(200, ["success": true, "data": ["code": "c2"]])
                case "/api/codex/setup":
                    return Self.httpJSON(200, [
                        "success": true,
                        "data": ["api_key": "sk-new-gpt", "base_url": YituoConfig.baseURL, "model": "gpt-6-sol"],
                    ])
                default:
                    return Self.httpJSON(200, ["success": true])
                }
            }
        )
        #expect(await box.token == "proof-xyz")
        #expect(regGrant.group == "gpt-codex")
        #expect(regGrant.recommendedModel == "gpt-6-sol")
    }

    @Test func modelCatalogOnlyAllowsGPTVisionAndBlocksClaude() async throws {
        let models = try await YituoModelCatalog.fetchModels(
            apiKey: "sk-valid",
            send: { _ in
                Self.httpJSON(200, [
                    "data": [
                        ["id": "gpt-image-2", "owned_by": "openai"],
                        ["id": "codex-auto-review", "owned_by": "openai"],
                        ["id": "whisper-1", "owned_by": "openai"],
                        ["id": "claude-sonnet-4-5", "owned_by": "anthropic"],
                        ["id": "gemini-2.5-flash", "owned_by": "google"],
                        ["id": "gpt-5.5", "owned_by": "openai"],
                        ["id": "gpt-6-sol", "owned_by": "openai"],
                        ["id": "gpt-6.1-sol", "owned_by": "openai"],
                    ]
                ])
            }
        )
        #expect(models.map(\.id) == ["gpt-6.1-sol", "gpt-6-sol", "gpt-5.5"])
        #expect(models.allSatisfy { !$0.id.lowercased().contains("claude") })

        await #expect(throws: YituoModelError.unauthorized) {
            _ = try await YituoModelCatalog.fetchModels(
                apiKey: "sk-expired",
                send: { _ in Self.httpJSON(401, ["error": ["message": "invalid"]]) }
            )
        }
    }
}
