import Foundation
import Network
import Security
import Testing
@testable import HealthKitManager

// MARK: Hilfen

private final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: (URLRequest, String) throws -> (Int, String) = { _, _ in (500, "") }
    nonisolated(unsafe) static var requests: [(url: String, body: String)] = []
    static let lock = NSLock()

    static func session(_ handler: @escaping (URLRequest, String) throws -> (Int, String)) -> URLSession {
        self.handler = handler
        requests = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: config)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: 4096), n > 0 { body.append(contentsOf: buffer[..<n]) }
        }
        let text = String(decoding: body, as: UTF8.self)
        Self.lock.withLock { Self.requests.append((request.url!.absoluteString, text)) }
        do {
            let (status, answer) = try Self.handler(request, text)
            let r = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(answer.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

private final class MemoryStore: CredentialStore {
    var value: Credentials?
    init(_ value: Credentials? = nil) { self.value = value }
    func load() -> Credentials? { value }
    func save(_ c: Credentials) throws { value = c }
    func clear() { value = nil }
}

private struct Signer {
    let key: SecKey
    init() { key = SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil)! }

    var jwks: String {
        // PKCS#1 bei 2048 Bit: 9 Bytes Kopf, 256 Bytes Modulus, dann Exponent 65537.
        let der = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)! as Data
        return #"{"keys":[{"kid":"k1","kty":"RSA","alg":"RS256","n":"\#(OAuth.base64url(der[9..<265]))","e":"AQAB"}]}"#
    }
    func token(alg: String = "RS256", iss: String = "https://auth.openai.com", aud: String = "app1", sub: String = "user1",
               nonce: String = "n", expiresIn: Double = 600) -> String {
        let payload = #"{"iss":"\#(iss)","aud":["\#(aud)"],"sub":"\#(sub)","email":"a@example.com","nonce":"\#(nonce)","exp":\#(Int(Date().timeIntervalSince1970 + expiresIn))}"#
        let head = OAuth.base64url(Data(#"{"alg":"\#(alg)","kid":"k1"}"#.utf8)) + "." + OAuth.base64url(Data(payload.utf8))
        let sig = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(head.utf8) as CFData, nil)! as Data
        return head + "." + OAuth.base64url(sig)
    }
}

private func query(_ url: URL) -> [String: String] {
    Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
}

/// Ruft den Empfänger wie ein Browser auf und liefert die erste Antwortzeile.
private func browse(_ path: String) async -> String {
    await withCheckedContinuation { done in
        let c = NWConnection(host: "127.0.0.1", port: 1455, using: .tcp)
        c.start(queue: .global())
        c.send(content: Data("GET \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8), completion: .idempotent)
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
            c.cancel()
            done.resume(returning: String(decoding: data ?? Data(), as: UTF8.self).components(separatedBy: "\r\n")[0])
        }
    }
}

private func credentials(expiresIn: Double) -> Credentials {
    Credentials(clientID: "app1", subject: "user1", email: "a@example.com", idToken: "id", accessToken: "old",
                refreshToken: "r1", expiresAt: Date().addingTimeInterval(expiresIn))
}

private func freshDefaults() -> UserDefaults { UserDefaults(suiteName: "test-" + UUID().uuidString)! }

// MARK: Tests

@Suite(.serialized) @MainActor struct ChatGPTAccountTests {
    // Adresse und Rückmeldung

    @Test func firstLoginURL() {
        let q = query(OAuth.authorizeURL(clientID: nil, hostID: "urn:uuid:1", idTokenHint: nil, state: "s", nonce: "n", verifier: "v"))
        #expect(q["client_id"] == "dynamic_agent_client")
        #expect(q["agent_name_hint"] == "HealthKitManager")
        #expect(q["redirect_uri"] == "http://127.0.0.1:1455/auth/callback")
        #expect(q["code_challenge_method"] == "S256")
        #expect(q["code_challenge"] == "TJRIXgwhrmxBzh3-e2v6zupato5AokdvUCCOUm9QYIA")
        #expect(q["scope"] == "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct")
        #expect(q["id_token_hint"] == nil)
    }

    @Test func returningLoginURL() {
        let q = query(OAuth.authorizeURL(clientID: "app1", hostID: "h", idTokenHint: "tok", state: "s", nonce: "n", verifier: "v"))
        #expect(q["client_id"] == "app1")
        #expect(q["id_token_hint"] == "tok")
        #expect(q["agent_name_hint"] == nil)
    }

    private func parse(_ q: String, saved: String? = nil) throws -> (code: String, clientID: String) {
        try OAuth.parseCallback(URLComponents(string: "/auth/callback?" + q)!, state: "s", savedClientID: saved)
    }

    @Test func callbackChecks() throws {
        #expect(try parse("code=a%2Bb&state=s&client_id=app1").code == "a+b")
        #expect(try parse("code=c&state=s", saved: "app1").clientID == "app1")
        #expect(throws: NutritionError.invalidAnswer) { try parse("code=c&state=falsch&client_id=app1") }
        #expect(throws: NutritionError.invalidAnswer) { try parse("code=c&state=s") }
        #expect(throws: NutritionError.accountMismatch) { try parse("code=c&state=s&client_id=app2", saved: "app1") }
        #expect(throws: NutritionError.cancelled) { try parse("error=access_denied&state=s") }
    }

    @Test func idTokenChecks() throws {
        let signer = Signer(), other = Signer()
        func check(_ token: String) throws -> String {
            try OAuth.verify(idToken: token, jwks: Data(signer.jwks.utf8), clientID: "app1", nonce: "n", now: Date()).subject
        }
        #expect(try check(signer.token()) == "user1")
        for bad in [other.token(), signer.token(alg: "none"), signer.token(iss: "https://evil.example"), signer.token(aud: "app2"),
                    signer.token(nonce: "x"), signer.token(expiresIn: -600), "a.b", ""] {
            #expect(throws: NutritionError.invalidAnswer) { try check(bad) }
        }
    }

    // Erneuerung

    private func account(_ store: MemoryStore, _ session: URLSession, defaults: UserDefaults = freshDefaults(),
                         present: ChatGPTAccount.Present? = nil) -> ChatGPTAccount {
        ChatGPTAccount(store: store, session: session, defaults: defaults, present: present)
    }

    @Test func validTokenNeedsNoRequest() async throws {
        let a = account(MemoryStore(credentials(expiresIn: 3600)), StubProtocol.session { _, _ in (500, "") })
        #expect(try await a.accessToken() == "old")
        #expect(StubProtocol.requests.isEmpty)
    }

    @Test func concurrentRefreshHappensOnce() async throws {
        let store = MemoryStore(credentials(expiresIn: 60))
        let a = account(store, StubProtocol.session { _, _ in (200, #"{"access_token":"new","refresh_token":"r2","expires_in":3600}"#) })
        let tokens = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<5 { group.addTask { try await a.accessToken() } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(tokens == Array(repeating: "new", count: 5))
        #expect(StubProtocol.requests.count == 1)
        #expect(StubProtocol.requests[0].body.contains("refresh_token=r1"))
        #expect(!StubProtocol.requests[0].body.contains("scope"))
        #expect(store.value?.refreshToken == "r2")
        #expect(store.value?.idToken == "id")
    }

    @Test(arguments: [#"{"error":"invalid_grant"}"#, #"{"error":{"code":"refresh_token_reused"}}"#])
    func revokedRefreshSignsOut(body: String) async {
        let store = MemoryStore(credentials(expiresIn: 0))
        let a = account(store, StubProtocol.session { _, _ in (400, body) })
        await #expect(throws: NutritionError.signedOut) { try await a.accessToken() }
        #expect(store.value == nil)
        #expect(!a.isSignedIn)
    }

    @Test func temporaryErrorsKeepCredentials() async {
        let store = MemoryStore(credentials(expiresIn: 0))
        let offline = account(store, StubProtocol.session { _, _ in throw URLError(.notConnectedToInternet) })
        await #expect(throws: NutritionError.offline) { try await offline.accessToken() }
        let broken = account(store, StubProtocol.session { _, _ in (503, "") })
        await #expect(throws: NutritionError.service(503)) { try await broken.accessToken() }
        #expect(store.value != nil)
    }

    private static let renewed = #"{"access_token":"new","refresh_token":"r2","expires_in":3600}"#

    @Test func rejectedAccessIsRenewedOnce() async throws {
        let store = MemoryStore(credentials(expiresIn: 3600))
        let a = account(store, StubProtocol.session { _, _ in (200, Self.renewed) })
        let used = try await a.perform {
            let token = try await a.accessToken()
            if token == "old" { throw NutritionError.signedOut }
            return token
        }
        #expect(used == "new")
        #expect(a.isSignedIn)
    }

    @Test func rejectedAccessWhileOfflineStaysSignedIn() async {
        let store = MemoryStore(credentials(expiresIn: 3600))
        let a = account(store, StubProtocol.session { _, _ in throw URLError(.notConnectedToInternet) })
        await #expect(throws: NutritionError.offline) { try await a.perform { throw NutritionError.signedOut } }
        #expect(a.isSignedIn)
    }

    @Test func rejectedAccessSignsOut() async {
        let store = MemoryStore(credentials(expiresIn: 3600))
        let a = account(store, StubProtocol.session { _, _ in (200, Self.renewed) })
        await #expect(throws: NutritionError.signedOut) { try await a.perform { throw NutritionError.signedOut } }
        #expect(store.value == nil)
        #expect(a.email == nil)
    }

    // Abmelden

    private static let discovery = #"{"revocation_endpoint":"https://auth.openai.com/api/accounts/oauth/revoke"}"#

    @Test func signOutRevokes() async {
        let store = MemoryStore(credentials(expiresIn: 3600))
        let a = account(store, StubProtocol.session { r, _ in (200, r.url!.path.contains("well-known") ? Self.discovery : "") })
        #expect(await a.signOut())
        #expect(StubProtocol.requests.last?.body.contains("token=r1") == true)
        #expect(store.value == nil)
    }

    @Test func signOutClearsEvenIfRevokeFails() async {
        let store = MemoryStore(credentials(expiresIn: 3600))
        let a = account(store, StubProtocol.session { _, _ in (500, "") })
        #expect(await a.signOut() == false)
        #expect(store.value == nil)
        #expect(!a.isSignedIn)
    }

    // Kompletter Login

    @Test func cancelledLoginCanRestartAndSucceed() async throws {
        let signer = Signer(), store = MemoryStore(), defaults = freshDefaults()
        var urls: [URL] = [], dismissed = 0, nonce = ""
        let session = StubProtocol.session { r, _ in
            r.url!.path.contains("jwks") ? (200, signer.jwks)
                : (200, #"{"access_token":"at","refresh_token":"rt","id_token":"\#(signer.token(nonce: nonce))","expires_in":3600,"scope":"openid chatgpt.tokens.use.direct"}"#)
        }
        let a = account(store, session, defaults: defaults) { url, closed in
            urls.append(url)
            if urls.count == 1 { closed(NutritionError.cancelled) } else {
                nonce = query(url)["nonce"]!
                Task {
                    _ = await browse("/auth/callback?code=boese&state=falsch&client_id=app9")   // wird ignoriert
                    _ = await browse("/auth/callback?code=c&state=\(query(url)["state"]!)&client_id=app1")
                }
            }
            return { dismissed += 1 }
        }
        await #expect(throws: NutritionError.cancelled) { try await a.signIn() }
        #expect(!a.isSignedIn)
        try await a.signIn()
        #expect(a.email == "a@example.com")
        #expect(store.value?.clientID == "app1")
        #expect(dismissed == 2)
        #expect(query(urls[0])["ext_agent_host_id"] == query(urls[1])["ext_agent_host_id"])
        #expect(StubProtocol.requests.first?.body.contains("code=c&") == true)

        // Nach dem Abmelden bleibt die Registrierung bekannt, außer bei „anderes Konto“.
        _ = await a.signOut()
        #expect(a.hasKnownAccount)
    }

    @Test func missingPlanScopeIsAskedAgain() async {
        let signer = Signer(), store = MemoryStore()
        var nonce = "", urls: [URL] = []
        let session = StubProtocol.session { r, _ in
            r.url!.path.contains("jwks") ? (200, signer.jwks)
                : (200, #"{"access_token":"at","refresh_token":"rt","id_token":"\#(signer.token(nonce: nonce))","expires_in":3600,"scope":"openid"}"#)
        }
        let a = account(store, session) { url, _ in
            nonce = query(url)["nonce"]!
            urls.append(url)
            Task { _ = await browse("/auth/callback?code=c&state=\(query(url)["state"]!)&client_id=app1") }
            return {}
        }
        await #expect(throws: NutritionError.planNotAllowed) { try await a.signIn() }
        #expect(store.value == nil)
        await #expect(throws: NutritionError.planNotAllowed) { try await a.signIn() }
        #expect(query(urls[0])["prompt"] == nil)
        #expect(query(urls[1])["prompt"] == "consent")
        #expect(query(urls[1])["client_id"] == "app1")
    }

    @Test func loopbackRestartsOnSamePort() async throws {
        var calls = 0
        let l = Loopback { _ in calls += 1 }
        try await l.start()
        try await l.start()
        #expect(await browse("/auth/callback?code=1") == "HTTP/1.1 200 OK")
        #expect(await browse("/favicon.ico") == "HTTP/1.1 404 Not Found")
        try await Task.sleep(for: .milliseconds(100))
        l.stop()
        #expect(calls == 1)
    }

    @Test func openAISessionWritesNothingToDisk() {
        #expect((URLSession.openAI.configuration.urlCache?.diskCapacity ?? 0) == 0)
        #expect(URLSession.openAI.configuration.httpCookieStorage !== HTTPCookieStorage.shared)
    }

    @Test func stoppedLoopbackDoesNotStartLater() async throws {
        let blocker = Loopback { _ in }, l = Loopback { _ in }
        try await blocker.start()
        let start = Task { try await l.start() }
        try await Task.sleep(for: .milliseconds(100))
        l.stop()
        blocker.stop()
        await #expect(throws: CancellationError.self) { try await start.value }
        l.stop()
    }

    @Test func keychainRoundTrip() throws {
        let store = KeychainStore(service: "test-" + UUID().uuidString)
        defer { store.clear() }
        #expect(store.load() == nil)
        var c = credentials(expiresIn: 10)
        try store.save(c)
        c.accessToken = "zwei"
        try store.save(c)
        #expect(store.load()?.accessToken == "zwei")
        store.clear()
        #expect(store.load() == nil)
    }
}
