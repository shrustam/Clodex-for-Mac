import CryptoKit
import Foundation
import Network
import AuthenticationServices
import Security
import AppKit

/// For Clodex on the Mac: the same flow and
/// secret names, only the window that presents the browser differs; keep the two alike (owner's uniformity rule).
/// OpenAI's local application flow (the system browser): the sign-in page opens in
/// ASWebAuthenticationSession, not shared-nothing SFSafariViewController — it shares Safari's cookies, so a user signed
/// in to ChatGPT in Safari only confirms (owner 25.11.2026); the app stays in front, so its loopback socket answers, the
/// browser returns the code only to 127.0.0.1; PKCE, the state and
/// the nonce checked, the identity token's RS256 signature verified with the issuer's keys. The session (access and
/// refresh tokens, client id, e-mail) is kept in the encrypted secrets file (Keys, "chatgpt_session"); token() refreshes it when old.
/// It is OpenAI's own «Sign in with ChatGPT» with plan usage for open-source local apps
/// (developers.openai.com/siwc/token-sharing-open-source, checked 30.11.2026): the button says «Continue with ChatGPT»,
/// the identity token and e-mail are kept ("chatgpt_hint") so a later sign-in skips choosing the account again
/// (id_token_hint, login_hint), dropped on a sign-out. The other way: the user's own OpenAI API key ("openai_api_key"),
/// used only while not signed in (owner 30.11.2026, alike for Claude).
final class ChatGptSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = ChatGptSignIn()
    static let ISSUER = "https://auth.openai.com"
    static let RESOURCE = "https://api.openai.com/v1"
    static let DYNAMIC = "dynamic_agent_client"
    static let KEY = "openai_api_key"
    private var listener: NWListener?
    private var browser: ASWebAuthenticationSession?
    private weak var anchor: NSWindow?
    private let queue = DispatchQueue(label: "clodex.chatgpt")

    struct Failure: Error, CustomStringConvertible { let description: String; init(_ d: String) { description = d } }

    private var session: [String: Any]? {
        Keys.get("chatgpt_session").flatMap { JSON.object(Data($0.utf8)) }
    }
    var account: String? { session.map { ($0["email"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "ChatGPT account" } }
    var apiKey: String? { Keys.get(Self.KEY).flatMap { $0.isEmpty ? nil : $0 } }
    var signedIn: Bool { account != nil || apiKey != nil }
    var usesKey: Bool { account == nil && apiKey != nil }

    /// The user's own OpenAI API key («sk-…»); nil when kept, else why not.
    func save(key: String) -> String? {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard k.range(of: #"^sk-[0-9A-Za-z_\-]{20,}$"#, options: .regularExpression) != nil else {
            return "This does not look like an OpenAI API key (sk-…)."
        }
        Keys.set(Self.KEY, k)
        return nil
    }

    func removeKey() { Keys.set(Self.KEY, "") }

    /// The last verified identity token and e-mail, for id_token_hint and login_hint.
    private var hint: [String: Any]? { Keys.get("chatgpt_hint").flatMap { JSON.object(Data($0.utf8)) } }

    func token() async throws -> String {
        guard let s = session else { throw Failure("Sign in to ChatGPT in the Clodex window.") }
        if let expires = (s["expires_at"] as? NSNumber)?.doubleValue, expires > Date().timeIntervalSince1970 * 1000 + 60_000,
           let token = s["access_token"] as? String { return token }
        let client = s["client_id"] as? String ?? ""
        do {
            let tokens = try await tokenRequest(["grant_type": "refresh_token", "client_id": client,
                                                 "refresh_token": s["refresh_token"] as? String ?? "", "resource": Self.RESOURCE])
            return save(tokens, client: client, email: s["email"] as? String ?? "", oldRefresh: s["refresh_token"] as? String ?? "",
                        grant: s["grant_id"] as? String ?? client)
        } catch let error as Http where [400, 401, 403].contains(error.code) {
            Keys.set("chatgpt_session", "")
            throw Failure("Signed out of ChatGPT: sign in again in the Clodex window.")
        }
    }

    /// Opens the sign-in over the given controller; finished(nil) when signed in, else the reason.
    func start(from window: NSWindow?, finished: @escaping (String?) -> Void) {
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)   // the loopback only
            let listener = try NWListener(using: params)
            self.listener?.cancel()
            self.listener = listener
            let state = Self.randomToken(), nonce = Self.randomToken(), verifier = Self.randomToken()
            var host = Keys.get("chatgpt_host") ?? ""
            if host.isEmpty { host = "urn:uuid:\(UUID().uuidString.lowercased())"; Keys.set("chatgpt_host", host) }
            let client = Keys.get("chatgpt_client").flatMap { $0.isEmpty ? nil : $0 } ?? Self.DYNAMIC
            var done = false
            func finish(_ reason: String?) {
                guard !done else { return }
                done = true
                listener.cancel()
                DispatchQueue.main.async {
                    self.browser?.cancel()
                    self.browser = nil
                    finished(reason)
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.serve(connection, state: state) { code, issuedClient in
                    Task {
                        do {
                            try await self?.finishSignIn(code: code, client: client, issuedClient: issuedClient, verifier: verifier,
                                                         nonce: nonce, callback: Self.callback(listener))
                            finish(nil)
                        } catch {
                            finish("\(error)")
                        }
                    }
                }
            }
            listener.stateUpdateHandler = { [weak self] st in
                guard case .ready = st else {
                    if case .failed(let e) = st { finish("The sign-in could not listen: \(e)") }
                    return
                }
                var fields: [(String, String)] = [("response_type", "code"), ("client_id", client), ("redirect_uri", Self.callback(listener)),
                    ("scope", "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"),
                    ("resource", Self.RESOURCE), ("ext_agent_host_id", host), ("state", state), ("nonce", nonce),
                    ("code_challenge_method", "S256"),
                    ("code_challenge", Self.encode(Data(SHA256.hash(data: Data(verifier.utf8)))))]
                if client == Self.DYNAMIC { fields.append(("agent_name_hint", "Clodex for Mac")) }
                else if let hint = self?.hint {
                    // a returning sign-in to the same account: no account selector (OpenAI's docs)
                    if let id = hint["id_token"] as? String, !id.isEmpty { fields.append(("id_token_hint", id)) }
                    if let mail = hint["email"] as? String, !mail.isEmpty { fields.append(("login_hint", mail)) }
                }
                let url = URL(string: Self.ISSUER + "/api/accounts/authorize?" + Self.form(fields))!
                DispatchQueue.main.async {
                    guard let self else { return }
                    // no scheme: the code comes to the loopback socket, the session is closed by finish()
                    let browser = ASWebAuthenticationSession(url: url, callbackURLScheme: nil) { _, error in
                        if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                            finish("Sign-in cancelled.")
                        }
                    }
                    browser.presentationContextProvider = self
                    browser.prefersEphemeralWebBrowserSession = false   // Safari's sign-ins
                    self.anchor = window
                    self.browser = browser
                    if !browser.start() { finish("The sign-in browser could not open.") }
                }
            }
            listener.start(queue: queue)
        } catch {
            finished("The sign-in could not start: \(error)")
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchor ?? NSApp.keyWindow ?? ASPresentationAnchor()
    }

    func signOut() {
        Keys.set("chatgpt_session", "")
        Keys.set("chatgpt_hint", "")     // OpenAI's docs: no id_token_hint after a sign-out
    }

    private static func callback(_ listener: NWListener) -> String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)/auth/callback" }

    /// One HTTP request on the loopback socket: the callback with our state answers a page and gives the code.
    private func serve(_ connection: NWConnection, state: String, got: @escaping (String, String?) -> Void) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
            let line = data.flatMap { String(data: $0, encoding: .utf8) }?.components(separatedBy: "\r\n").first ?? ""
            let parts = line.split(separator: " ")
            let url = parts.count > 1 ? URLComponents(string: "http://127.0.0.1" + parts[1]) : nil
            let query = Dictionary((url?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            let valid = parts.first == "GET" && url?.path == "/auth/callback" && query["state"] == state
            let body = valid ? Self.RETURN_PAGE : "Invalid callback."
            let head = "HTTP/1.1 \(valid ? "200 OK" : "400 Bad Request")\r\nContent-Type: \(valid ? "text/html" : "text/plain"); charset=UTF-8\r\n"
                + "Content-Length: \(body.utf8.count)\r\nReferrer-Policy: no-referrer\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
            connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
            if valid {
                if let code = query["code"] { got(code, query["client_id"]) } else { got("", nil) }
            }
        }
    }

    private func finishSignIn(code: String, client: String, issuedClient: String?, verifier: String, nonce: String, callback: String) async throws {
        guard !code.isEmpty else { throw Failure("ChatGPT plan access was declined.") }
        let issued: String
        if client == Self.DYNAMIC {
            guard let id = issuedClient, !id.isEmpty else { throw Failure("ChatGPT did not return a client ID.") }
            issued = id
        } else {
            // a returning sign-in keeps its registration: another client ID in the callback is refused (OpenAI's docs)
            if let id = issuedClient, !id.isEmpty, id != client { throw Failure("ChatGPT returned another client ID.") }
            issued = client
        }
        let tokens = try await tokenRequest(["grant_type": "authorization_code", "client_id": issued, "code": code,
                                             "code_verifier": verifier, "redirect_uri": callback, "resource": Self.RESOURCE])
        guard (tokens["scope"] as? String ?? "").split(separator: " ").contains("chatgpt.tokens.use.direct") else {
            throw Failure("Allow Clodex to use your ChatGPT plan when signing in.")
        }
        guard !(tokens["refresh_token"] as? String ?? "").isEmpty else { throw Failure("ChatGPT gave no refresh token.") }
        let identity = try await verifyIdentity(tokens["id_token"] as? String ?? "", client: issued, nonce: nonce)
        Keys.set("chatgpt_client", issued)
        Keys.set("chatgpt_hint", String(decoding: JSON.data(["id_token": tokens["id_token"] as? String ?? "",
                                                             "email": identity["email"] as? String ?? ""]), as: UTF8.self))
        _ = save(tokens, client: issued, email: identity["email"] as? String ?? "", oldRefresh: "", grant: UUID().uuidString)
    }

    @discardableResult
    private func save(_ tokens: [String: Any], client: String, email: String, oldRefresh: String, grant: String) -> String {
        let token = tokens["access_token"] as? String ?? ""
        let refresh = (tokens["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? oldRefresh
        let expires = Date().timeIntervalSince1970 * 1000 + 1000 * ((tokens["expires_in"] as? NSNumber)?.doubleValue ?? 3600)
        let session: [String: Any] = ["access_token": token, "refresh_token": refresh, "client_id": client, "email": email,
                                      "grant_id": grant, "expires_at": expires]
        Keys.set("chatgpt_session", String(decoding: JSON.data(session), as: UTF8.self))
        return token
    }

    private func verifyIdentity(_ token: String, client: String, nonce: String) async throws -> [String: Any] {
        let parts = token.split(separator: ".").map(String.init)
        guard parts.count == 3, let header = Self.decode(parts[0]).flatMap({ JSON.object($0) }),
              header["alg"] as? String == "RS256" else { throw Failure("Invalid ChatGPT identity token.") }
        let meta = try await Self.discovery()
        guard let jwksUri = meta["jwks_uri"] as? String, Self.issuerHost(jwksUri) else { throw Failure("ChatGPT keys unavailable.") }
        let (data, _) = try await URLSession.shared.data(from: URL(string: jwksUri)!)
        let keys = (JSON.object(data)?["keys"] as? [[String: Any]]) ?? []
        guard let jwk = keys.first(where: { $0["kid"] as? String == header["kid"] as? String }),
              let n = Self.decode(jwk["n"] as? String ?? ""), let e = Self.decode(jwk["e"] as? String ?? ""),
              let key = SecKeyCreateWithData(Self.rsaPublicKey(n, e) as CFData,
                                             [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil),
              let signature = Self.decode(parts[2]) else { throw Failure("ChatGPT signing key unavailable.") }
        let valid = SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data((parts[0] + "." + parts[1]).utf8) as CFData,
                                          signature as CFData, nil)
        guard let claims = Self.decode(parts[1]).flatMap({ JSON.object($0) }) else { throw Failure("Invalid ChatGPT identity token.") }
        let audience: Bool
        if let list = claims["aud"] as? [String] {
            audience = list.contains(client) && (list.count == 1 || claims["azp"] as? String == client)
        } else { audience = claims["aud"] as? String == client }
        let now = Date().timeIntervalSince1970
        guard valid, claims["iss"] as? String == Self.ISSUER, audience, claims["nonce"] as? String == nonce,
              ((claims["exp"] as? NSNumber)?.doubleValue ?? 0) > now, ((claims["iat"] as? NSNumber)?.doubleValue ?? .infinity) <= now + 60,
              !(claims["sub"] as? String ?? "").isEmpty else { throw Failure("Could not verify the ChatGPT identity.") }
        return claims
    }

    private static func discovery() async throws -> [String: Any] {
        let (data, _) = try await URLSession.shared.data(from: URL(string: ISSUER + "/.well-known/openid-configuration")!)
        guard let meta = JSON.object(data), meta["issuer"] as? String == ISSUER else { throw Failure("ChatGPT sign-in unavailable.") }
        return meta
    }

    private static func issuerHost(_ url: String) -> Bool {
        guard let u = URL(string: url) else { return false }
        return u.scheme == "https" && u.host == URL(string: ISSUER)!.host && u.user == nil
    }

    struct Http: Error, CustomStringConvertible { let code: Int; let description: String }

    private func tokenRequest(_ values: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: Self.ISSUER + "/api/accounts/oauth/token")!, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.form(values.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }).utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code), let json = JSON.object(data) else {
            throw Http(code: code, description: "ChatGPT sign-in: HTTP \(code)")
        }
        return json
    }

    private static func form(_ fields: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields.map { "\($0.0.addingPercentEncoding(withAllowedCharacters: allowed)!)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed)!)" }
            .joined(separator: "&")
    }

    private static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return encode(Data(bytes))
    }

    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ text: String) -> Data? {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }

    /// PKCS#1 RSAPublicKey DER of modulus n and exponent e (SecKeyCreateWithData takes it).
    static func rsaPublicKey(_ n: Data, _ e: Data) -> Data {
        func length(_ count: Int) -> Data {
            if count < 128 { return Data([UInt8(count)]) }
            var bytes = [UInt8](), c = count
            while c > 0 { bytes.insert(UInt8(c & 0xff), at: 0); c >>= 8 }
            return Data([0x80 | UInt8(bytes.count)] + bytes)
        }
        func integer(_ d: Data) -> Data {
            var v = d
            if let first = v.first, first & 0x80 != 0 { v.insert(0, at: 0) }
            return Data([0x02]) + length(v.count) + v
        }
        let body = integer(n) + integer(e)
        return Data([0x30]) + length(body.count) + body
    }

    static let RETURN_PAGE = """
    <!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Back to Clodex</title><style>body{margin:0;min-height:100vh;display:grid;place-items:center;padding:24px;
    box-sizing:border-box;background:#eef4fd;color:#20304a;font:16px/1.5 system-ui,sans-serif;text-align:center}
    main{width:min(100%,360px);padding:30px 24px;background:#fff;border:1px solid #dce5ef;border-radius:20px}
    h1{font-size:25px;margin:0 0 8px}p{margin:0;color:#54647a}</style>
    <main><h1>Back to Clodex</h1><p>Signed in. Close this page to return to Clodex.</p></main>
    <script>history.replaceState(null, "", "/connected");</script></html>
    """
}
