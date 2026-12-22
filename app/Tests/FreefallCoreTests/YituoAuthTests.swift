import Foundation
import Testing
@testable import FreefallCore

@Suite struct YituoAuthTests {
    private static func makeDevice(code: String = "BCDF-GHJK", origin: String = YituoConfig.origin) -> YituoDeviceStart {
        YituoDeviceStart(
            deviceCode: "secret-device-code-never-logged",
            userCode: code,
            verificationURI: "\(origin)/app-authorize",
            verificationURIComplete: "\(origin)/app-authorize?code=\(code)",
            expiresIn: 600,
            interval: 5
        )
    }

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

    @Test func browserLinksCarryRedirectAndOptionalInvite() throws {
        let plain = try YituoAuth.buildBrowserLinks(device: Self.makeDevice(), inviteURL: "")
        #expect(plain.login.absoluteString == "https://www.yituohub.si/sign-in?redirect=/app-authorize?code%3DBCDF-GHJK"
                || plain.login.absoluteString == "https://www.yituohub.si/sign-in?redirect=%2Fapp-authorize%3Fcode%3DBCDF-GHJK")
        let loginComp = try #require(URLComponents(url: plain.login, resolvingAgainstBaseURL: false))
        #expect(loginComp.path == "/sign-in")
        #expect(loginComp.queryItems?.first(where: { $0.name == "redirect" })?.value == "/app-authorize?code=BCDF-GHJK")
        #expect(loginComp.queryItems?.first(where: { $0.name == "aff" }) == nil)

        let withAff = try YituoAuth.buildBrowserLinks(
            device: Self.makeDevice(),
            inviteURL: "https://www.yituohub.si/sign-up?aff=TEAM42"
        )
        let regComp = try #require(URLComponents(url: withAff.register, resolvingAgainstBaseURL: false))
        #expect(regComp.path == "/sign-up")
        #expect(regComp.queryItems?.first(where: { $0.name == "aff" })?.value == "TEAM42")
        #expect(regComp.queryItems?.first(where: { $0.name == "redirect" })?.value == "/app-authorize?code=BCDF-GHJK")
    }

    @Test func browserLinksRejectForeignOriginAndBadInvite() {
        #expect(throws: YituoAuthError.self) {
            _ = try YituoAuth.buildBrowserLinks(device: Self.makeDevice(origin: "https://evil.example"))
        }
        #expect(throws: YituoAuthError.self) {
            _ = try YituoAuth.buildBrowserLinks(
                device: Self.makeDevice(),
                inviteURL: "https://evil.example/sign-up?aff=TEAM42"
            )
        }
    }

    @Test func pollHandlesPendingSlowDownAndGrantsOnce() async throws {
        actor State {
            var calls = 0
            var sleeps: [TimeInterval] = []
            func next() -> Int { calls += 1; return calls }
            func recordSleep(_ s: TimeInterval) { sleeps.append(s) }
        }
        let state = State()
        let start = Date(timeIntervalSince1970: 1_000)

        let grant = try await YituoAuth.pollUntilGranted(
            device: Self.makeDevice(),
            startedAt: start,
            now: { start },
            sleep: { s in await state.recordSleep(s) },
            send: { _ in
                let idx = await state.next()
                if idx == 1 {
                    return Self.httpJSON(200, ["success": false, "error": "authorization_pending", "interval": 5])
                }
                if idx == 2 {
                    return Self.httpJSON(200, ["success": false, "error": "slow_down", "interval": 10])
                }
                return Self.httpJSON(200, [
                    "success": true,
                    "message": "",
                    "data": [
                        "api_key": "sk-yituo-swift-test-key",
                        "base_url": YituoConfig.baseURL,
                        "group": "default",
                        "app_id": YituoConfig.appID,
                        "user": ["id": 7, "username": "alice", "display_name": "Alice"],
                    ],
                ])
            }
        )

        #expect(grant.apiKey == "sk-yituo-swift-test-key")
        #expect(grant.user.displayName == "Alice")
        let recorded = await state.sleeps
        #expect(recorded == [5, 5, 10])
    }

    @Test func pollStopsAfterThreeConsecutiveNetworkErrors() async {
        actor Counter {
            var count = 0
            func inc() { count += 1 }
        }
        let counter = Counter()
        let start = Date(timeIntervalSince1970: 1_000)

        do {
            _ = try await YituoAuth.pollUntilGranted(
                device: Self.makeDevice(),
                startedAt: start,
                now: { start },
                sleep: { _ in },
                send: { _ in
                    await counter.inc()
                    throw URLError(.notConnectedToInternet)
                }
            )
            Issue.record("expected network_error")
        } catch let err as YituoAuthError {
            #expect(err.code == "network_error")
        } catch {
            Issue.record("unexpected error \(error)")
        }
        #expect(await counter.count == 3)
    }

    @Test func modelCatalogFiltersVisionAndDetects401() async throws {
        let models = try await YituoModelCatalog.fetchModels(
            apiKey: "sk-valid",
            send: { _ in
                Self.httpJSON(200, [
                    "data": [
                        ["id": "gpt-image-1", "owned_by": "openai"],
                        ["id": "whisper-1", "owned_by": "openai"],
                        ["id": "gpt-5.2-codex", "owned_by": "codex"],
                        ["id": "gemini-2.5-flash", "owned_by": "google"],
                        ["id": "claude-sonnet-4-5", "owned_by": "anthropic"],
                    ]
                ])
            }
        )
        #expect(models.map(\.id) == ["claude-sonnet-4-5", "gemini-2.5-flash", "gpt-5.2-codex"])

        await #expect(throws: YituoModelError.unauthorized) {
            _ = try await YituoModelCatalog.fetchModels(
                apiKey: "sk-expired",
                send: { _ in Self.httpJSON(401, ["error": ["message": "invalid"]]) }
            )
        }
    }
}
