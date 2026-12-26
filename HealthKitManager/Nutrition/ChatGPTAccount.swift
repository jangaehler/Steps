import AuthenticationServices
import Foundation

/// Anmeldung mit dem ChatGPT-Abo: Login, Erneuerung und Abmelden.
@MainActor
final class ChatGPTAccount: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    /// Öffnet das Anmeldefenster. `closed` meldet Abbruch, die Rückgabe schließt das Fenster.
    typealias Present = (_ url: URL, _ closed: @escaping (Error) -> Void) -> (() -> Void)

    @Published private(set) var email: String?
    var isSignedIn: Bool { credentials != nil }
    /// Es gibt eine frühere Registrierung, die beim nächsten Login wiederverwendet wird.
    @Published private(set) var hasKnownAccount: Bool

    private enum Key {
        static let host = "chatgpt_host_id", client = "chatgpt_client_id", subject = "chatgpt_subject"
        /// Beim letzten Login fehlte die Erlaubnis zur Abo-Nutzung; ohne erneute Nachfrage bliebe es dabei.
        static let askConsent = "chatgpt_ask_consent"
    }

    private let store: CredentialStore
    private let session: URLSession
    private let defaults: UserDefaults
    private let present: Present?
    private var credentials: Credentials? { didSet { email = credentials?.email } }
    private var refreshing: Task<String, Error>?
    private var loopback: Loopback?
    private var waiting: CheckedContinuation<URLComponents, Error>?

    init(store: CredentialStore = KeychainStore(), session: URLSession = .openAI, defaults: UserDefaults = .standard, present: Present? = nil) {
        self.store = store
        self.session = session
        self.defaults = defaults
        self.present = present
        hasKnownAccount = defaults.string(forKey: Key.client) != nil
        super.init()
        credentials = store.load()
        email = credentials?.email
    }

    // MARK: Anmelden

    func signIn(newAccount: Bool = false) async throws {
        guard loopback == nil else { throw NutritionError.cancelled }
        do {
            let hostID = defaults.string(forKey: Key.host) ?? "urn:uuid:" + UUID().uuidString.lowercased()
            defaults.set(hostID, forKey: Key.host)
            let savedID = newAccount ? nil : defaults.string(forKey: Key.client)
            let (state, nonce, verifier) = (OAuth.random(), OAuth.random(), OAuth.random())
            let url = OAuth.authorizeURL(clientID: savedID, hostID: hostID, idTokenHint: savedID == nil ? nil : credentials?.idToken,
                                         askConsent: savedID != nil && defaults.bool(forKey: Key.askConsent),
                                         state: state, nonce: nonce, verifier: verifier)
            let (code, clientID) = try OAuth.parseCallback(try await callback(for: url, state: state), state: state, savedClientID: savedID)

            let answer = try await token(["grant_type": "authorization_code", "client_id": clientID, "code": code,
                                          "code_verifier": verifier, "redirect_uri": Loopback.redirectURI])
            guard let idToken = answer.id_token, let refreshToken = answer.refresh_token else { throw NutritionError.invalidAnswer }
            let jwks = try await data(for: URLRequest(url: OAuth.jwksURL, timeoutInterval: 30))
            let identity = try OAuth.verify(idToken: idToken, jwks: jwks, clientID: clientID, nonce: nonce, now: Date())
            if savedID != nil, let known = defaults.string(forKey: Key.subject), known != identity.subject {
                throw NutritionError.accountMismatch
            }
            defaults.set(clientID, forKey: Key.client)
            defaults.set(identity.subject, forKey: Key.subject)
            hasKnownAccount = true
            let planAllowed = (answer.scope ?? "").split(separator: " ").contains(Substring(OAuth.planScope))
            defaults.set(!planAllowed, forKey: Key.askConsent)
            guard planAllowed else { throw NutritionError.planNotAllowed }

            let new = Credentials(clientID: clientID, subject: identity.subject, email: identity.email, idToken: idToken,
                                  accessToken: answer.access_token, refreshToken: refreshToken, expiresAt: answer.expiry)
            try store.save(new)
            credentials = new
        } catch { throw NutritionError(error) }
    }

    private func callback(for url: URL, state: String) async throws -> URLComponents {
        let loop = Loopback { [weak self] url in
            // Fremde oder veraltete Rückmeldungen ignorieren.
            guard url.queryItems?.first(where: { $0.name == "state" })?.value == state else { return }
            self?.finish(.success(url))
        }
        loopback = loop
        var dismiss: (() -> Void)?
        defer { dismiss?(); loop.stop(); loopback = nil }
        try await loop.start()
        return try await withCheckedThrowingContinuation { continuation in
            waiting = continuation
            dismiss = (present ?? openBrowser)(url) { [weak self] error in self?.finish(.failure(error)) }
        }
    }

    private func finish(_ result: Result<URLComponents, Error>) {
        waiting?.resume(with: result)
        waiting = nil
    }

    private func openBrowser(_ url: URL, closed: @escaping (Error) -> Void) -> (() -> Void) {
        // Die Rückmeldung kommt über Loopback; das Schema dient nur als Pflichtangabe.
        let browser = ASWebAuthenticationSession(url: url, callback: .customScheme("healthkitmanager")) { _, _ in
            Task { @MainActor in closed(NutritionError.cancelled) }
        }
        browser.presentationContextProvider = self
        if !browser.start() { closed(NutritionError.service(0)) }
        return { browser.cancel() }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor(windowScene: scenes[0])
    }

    /// Nach einem App-Wechsel, etwa zur Authenticator-App, kann iOS den Empfänger beendet haben.
    func returnedFromBackground() {
        guard waiting != nil, let loopback else { return }
        Task { do { try await loopback.start() } catch { finish(.failure(error)) } }
    }

    // MARK: Nutzen

    /// Gültiger Zugriff; erneuert ihn kurz vor Ablauf. Parallele Aufrufe teilen sich eine Erneuerung.
    func accessToken() async throws -> String {
        guard let current = credentials else { throw NutritionError.signedOut }
        if current.expiresAt.timeIntervalSinceNow > 300 { return current.accessToken }
        return try await renew(current)
    }

    private func renew(_ current: Credentials) async throws -> String {
        let task = refreshing ?? Task {
            defer { refreshing = nil }
            return try await refresh(current)
        }
        refreshing = task
        return try await task.value
    }

    /// Lehnt OpenAI den Zugriff ab, wird er einmal erneuert. Erst wenn das nicht hilft, folgt die Abmeldung.
    func perform<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() } catch NutritionError.signedOut {
            guard let current = credentials else { throw NutritionError.signedOut }
            _ = try await renew(current)
            do { return try await work() } catch NutritionError.signedOut {
                forget()
                throw NutritionError.signedOut
            }
        }
    }

    private func refresh(_ old: Credentials) async throws -> String {
        do {
            let answer = try await token(["grant_type": "refresh_token", "client_id": old.clientID, "refresh_token": old.refreshToken])
            var new = old
            new.accessToken = answer.access_token
            new.refreshToken = answer.refresh_token ?? old.refreshToken
            new.idToken = answer.id_token ?? old.idToken
            new.expiresAt = answer.expiry
            credentials = new
            try? store.save(new)   // Schlägt das fehl, gilt der neue Zugriff bis zum Neustart.
            return new.accessToken
        } catch NutritionError.signedOut {
            forget()
            throw NutritionError.signedOut
        } catch { throw NutritionError(error) }
    }

    // MARK: Abmelden

    /// Meldet lokal immer ab. `false`: OpenAI hat den Widerruf nicht bestätigt.
    func signOut() async -> Bool {
        _ = try? await refreshing?.value
        guard let current = credentials else { return true }
        defer { forget() }
        struct Discovery: Decodable { let revocation_endpoint: URL }
        do {
            let discovery = try await data(for: URLRequest(url: OAuth.discoveryURL, timeoutInterval: 10))
            let endpoint = try JSONDecoder().decode(Discovery.self, from: discovery).revocation_endpoint
            guard endpoint.scheme == "https", endpoint.host() == "auth.openai.com" else { return false }
            _ = try await data(for: post(endpoint, ["token": current.refreshToken, "token_type_hint": "refresh_token",
                                                    "client_id": current.clientID], timeout: 10))
            return true
        } catch { return false }
    }

    private func forget() {
        store.clear()
        credentials = nil
    }

    // MARK: Netz

    private struct TokenAnswer: Decodable {
        let access_token: String
        let refresh_token, id_token, scope: String?
        let expires_in: Double?
        var expiry: Date { Date().addingTimeInterval(expires_in ?? 3600) }
    }

    private func token(_ values: [String: String]) async throws -> TokenAnswer {
        let request = post(OAuth.tokenURL, values.merging(["resource": OAuth.resource]) { $1 }, timeout: 30)
        return try JSONDecoder().decode(TokenAnswer.self, from: try await data(for: request))
    }

    private func post(_ url: URL, _ values: [String: String], timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(OAuth.form(values).utf8)
        return request
    }

    private static let endedSession: Set = ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
                                            "refresh_token_invalidated", "refresh_token_reused"]

    private func data(for request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status != 200 else { return data }
        let error = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"]
        let code = error as? String ?? (error as? [String: Any])?["code"] as? String
        throw code.map(Self.endedSession.contains) == true ? NutritionError.signedOut : .service(status)
    }
}
