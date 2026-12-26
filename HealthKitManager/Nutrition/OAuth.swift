import CryptoKit
import Foundation
import Security

/// Reine Prüfungen und Adressen für „Continue with ChatGPT“.
/// Vorgaben: https://developers.openai.com/siwc/token-sharing-open-source/sign-in
enum OAuth {
    static let issuer = "https://auth.openai.com"
    static let tokenURL = URL(string: issuer + "/api/accounts/oauth/token")!
    static let jwksURL = URL(string: issuer + "/.well-known/jwks.json")!
    static let discoveryURL = URL(string: issuer + "/.well-known/openid-configuration")!
    static let resource = "https://api.openai.com/v1"
    static let planScope = "chatgpt.tokens.use.direct"

    static func random() -> String {
        base64url(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func decode(_ text: some StringProtocol) -> Data? {
        let base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4))
    }

    static func form(_ values: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return values.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
    }

    static func authorizeURL(clientID: String?, hostID: String, idTokenHint: String?, askConsent: Bool = false,
                             state: String, nonce: String, verifier: String) -> URL {
        var values = [
            "client_id": clientID ?? "dynamic_agent_client", "ext_agent_host_id": hostID, "response_type": "code",
            "redirect_uri": Loopback.redirectURI,
            "scope": "openid profile email offline_access resource.invoke " + planScope,
            "resource": resource, "state": state, "nonce": nonce, "code_challenge_method": "S256",
            "code_challenge": base64url(Data(SHA256.hash(data: Data(verifier.utf8)))),
        ]
        if clientID == nil { values["agent_name_hint"] = "HealthKitManager" }
        values["id_token_hint"] = idTokenHint
        if askConsent { values["prompt"] = "consent" }
        return URL(string: issuer + "/api/accounts/authorize?" + form(values))!
    }

    static func parseCallback(_ url: URLComponents, state: String, savedClientID: String?) throws -> (code: String, clientID: String) {
        func value(_ name: String) -> String? { url.queryItems?.first { $0.name == name }?.value }
        guard value("state") == state else { throw NutritionError.invalidAnswer }
        if let error = value("error") { throw error == "access_denied" ? NutritionError.cancelled : .invalidAnswer }
        guard let code = value("code"), let clientID = value("client_id") ?? savedClientID else { throw NutritionError.invalidAnswer }
        if let savedClientID, savedClientID != clientID { throw NutritionError.accountMismatch }
        return (code, clientID)
    }

    private struct Header: Decodable { let alg: String; let kid: String }
    private struct Keys: Decodable {
        struct Key: Decodable { let kid: String?; let kty: String; let n: String?; let e: String? }
        let keys: [Key]
    }

    static func verify(idToken: String, jwks: Data, clientID: String, nonce: String, now: Date) throws -> (subject: String, email: String) {
        let parts = idToken.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let head = decode(parts[0]), let body = decode(parts[1]), let signature = decode(parts[2]),
              let header = try? JSONDecoder().decode(Header.self, from: head), header.alg == "RS256",
              let keys = try? JSONDecoder().decode(Keys.self, from: jwks).keys,
              let jwk = keys.first(where: { $0.kid == header.kid && $0.kty == "RSA" }),
              let n = jwk.n.flatMap(decode), let e = jwk.e.flatMap(decode), let key = rsaKey(n: n, e: e),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data("\(parts[0]).\(parts[1])".utf8) as CFData,
                                    signature as CFData, nil),
              let claims = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              claims["iss"] as? String == issuer,
              (claims["aud"] as? [String] ?? [claims["aud"] as? String ?? ""]).contains(clientID),
              claims["nonce"] as? String == nonce,
              let expiry = claims["exp"] as? Double, expiry > now.timeIntervalSince1970,
              let subject = claims["sub"] as? String
        else { throw NutritionError.invalidAnswer }
        return (subject, claims["email"] as? String ?? "ChatGPT")
    }

    /// Baut aus Modulus und Exponent den PKCS#1-Schlüssel, den Security erwartet.
    private static func rsaKey(n: Data, e: Data) -> SecKey? {
        func der(_ tag: UInt8, _ content: Data) -> Data {
            var length = Data()
            if content.count < 128 { length = Data([UInt8(content.count)]) } else {
                var rest = content.count, bytes = Data()
                while rest > 0 { bytes.insert(UInt8(rest & 0xff), at: 0); rest >>= 8 }
                length = Data([0x80 | UInt8(bytes.count)]) + bytes
            }
            return Data([tag]) + length + content
        }
        func integer(_ d: Data) -> Data { der(2, (d.first ?? 0) & 0x80 == 0 ? d : Data([0]) + d) }
        return SecKeyCreateWithData(der(0x30, integer(n) + integer(e)) as CFData,
                                    [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil)
    }
}
