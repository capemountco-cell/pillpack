import Foundation
import Observation
import Security

/// Minimal Keychain wrapper (generic passwords, this device only, readable after first unlock).
enum Keychain {
    static let service = "com.capemount.pillpack"

    static func set(_ data: Data?, for key: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: key]
        SecItemDelete(query as CFDictionary)
        guard let data else { return }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> Data? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: key,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }
}

struct AuthSession: Codable, Equatable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var userID: String
    var email: String?

    var isExpired: Bool { expiresAt < Date().addingTimeInterval(60) }
}

enum APIError: LocalizedError, Equatable {
    case offline
    case notSignedIn
    case server(status: Int, code: String, message: String)
    case decoding
    case notConfigured

    var errorDescription: String? {
        switch self {
        case .offline: return "You're offline. Everything is saved on your iPhone and will sync when you're back online."
        case .notSignedIn: return "Sign in to use cloud features."
        case .server(_, _, let message): return message
        case .decoding: return "The server sent something unexpected. Try again later."
        case .notConfigured: return "Cloud features are not configured in this build."
        }
    }
}

/// A small hand-written client for the parts of Supabase Pillpack uses: email/password and
/// Sign in with Apple auth, the pillpack_* RPCs, and the pillpack-api Edge Function.
/// Only the public anon key ships in the app; it can do nothing without row-level security allowing it.
@MainActor
@Observable
final class SupabaseClient {
    let baseURL: URL?
    let anonKey: String
    @ObservationIgnored private let session: URLSession
    private(set) var auth: AuthSession?

    private static let sessionKey = "supabase.session"

    init(bundle: Bundle = .main, session: URLSession = .shared) {
        let url = bundle.object(forInfoDictionaryKey: "PillpackSupabaseURL") as? String
        baseURL = url.flatMap(URL.init(string:))
        anonKey = bundle.object(forInfoDictionaryKey: "PillpackSupabaseAnonKey") as? String ?? ""
        self.session = session
        if let data = Keychain.get(Self.sessionKey) {
            auth = try? JSONDecoder().decode(AuthSession.self, from: data)
        }
    }

    var isConfigured: Bool { baseURL != nil && !anonKey.isEmpty }
    var isSignedIn: Bool { auth != nil }

    private func store(_ s: AuthSession?) {
        auth = s
        Keychain.set(s.flatMap { try? JSONEncoder().encode($0) }, for: Self.sessionKey)
    }

    // MARK: Auth

    private struct TokenResponse: Decodable {
        struct User: Decodable { let id: String; let email: String? }
        let access_token: String?
        let refresh_token: String?
        let expires_in: Double?
        let user: User?
    }

    private func adopt(_ t: TokenResponse) throws {
        guard let access = t.access_token, let refresh = t.refresh_token, let user = t.user else { throw APIError.decoding }
        store(AuthSession(accessToken: access, refreshToken: refresh, expiresAt: Date().addingTimeInterval(t.expires_in ?? 3600),
                          userID: user.id, email: user.email))
    }

    func signIn(email: String, password: String) async throws {
        let t: TokenResponse = try await send("auth/v1/token?grant_type=password", body: ["email": email, "password": password], authorized: false)
        try adopt(t)
    }

    /// Returns true when signed in immediately, false when the project requires email confirmation.
    func signUp(email: String, password: String) async throws -> Bool {
        let t: TokenResponse = try await send("auth/v1/signup", body: ["email": email, "password": password], authorized: false)
        if t.access_token != nil { try adopt(t); return true }
        return false
    }

    func signInWithApple(idToken: String, nonce: String) async throws {
        let t: TokenResponse = try await send("auth/v1/token?grant_type=id_token",
                                              body: ["provider": "apple", "id_token": idToken, "nonce": nonce], authorized: false)
        try adopt(t)
    }

    func sendPasswordReset(email: String) async throws {
        let _: EmptyResponse = try await send("auth/v1/recover", body: ["email": email], authorized: false)
    }

    func signOut() async {
        if auth != nil {
            let _: EmptyResponse? = try? await send("auth/v1/logout", body: [String: String](), authorized: true)
        }
        store(nil)
    }

    func forgetSession() { store(nil) }

    private func refreshIfNeeded() async throws {
        guard let a = auth else { throw APIError.notSignedIn }
        guard a.isExpired else { return }
        do {
            let t: TokenResponse = try await send("auth/v1/token?grant_type=refresh_token", body: ["refresh_token": a.refreshToken], authorized: false)
            try adopt(t)
        } catch APIError.server(let status, _, _) where status == 400 || status == 401 {
            store(nil)
            throw APIError.notSignedIn
        }
    }

    // MARK: API

    struct EmptyResponse: Decodable {}

    func rpc<T: Decodable, B: Encodable>(_ name: String, _ body: B) async throws -> T {
        try await refreshIfNeeded()
        return try await send("rest/v1/rpc/\(name)", body: body, authorized: true)
    }

    /// Calls the pillpack-api Edge Function. Works signed out (anon key) for public drug lookups.
    func function<T: Decodable>(_ body: [String: Any]) async throws -> T {
        if auth != nil { try? await refreshIfNeeded() }
        let data = try JSONSerialization.data(withJSONObject: body)
        return try await sendRaw("functions/v1/pillpack-api", body: data, authorized: auth != nil)
    }

    private func send<T: Decodable, B: Encodable>(_ path: String, body: B, authorized: Bool) async throws -> T {
        try await sendRaw(path, body: try JSONEncoder().encode(body), authorized: authorized)
    }

    private func sendRaw<T: Decodable>(_ path: String, body: Data, authorized: Bool) async throws -> T {
        guard let baseURL, let url = URL(string: path, relativeTo: baseURL) else { throw APIError.notConfigured }
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(anonKey, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(authorized ? (auth?.accessToken ?? anonKey) : anonKey)", forHTTPHeaderField: "Authorization")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch let e as URLError where [URLError.Code.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost, .dataNotAllowed].contains(e.code) {
            throw APIError.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw Self.parseError(status: status, data: data)
        }
        if T.self == EmptyResponse.self, let empty = EmptyResponse() as? T { return empty }
        if data.isEmpty, let empty = EmptyResponse() as? T { return empty }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw APIError.decoding }
    }

    static func parseError(status: Int, data: Data) -> APIError {
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if let err = obj?["error"] as? [String: Any] {
            return .server(status: status, code: err["code"] as? String ?? "error", message: err["message"] as? String ?? "Something went wrong.")
        }
        let message = obj?["msg"] as? String ?? obj?["message"] as? String ?? obj?["error_description"] as? String
            ?? (status == 401 ? "Please sign in again." : "Something went wrong (\(status)). Try again.")
        let code = obj?["error_code"] as? String ?? obj?["code"] as? String ?? "http_\(status)"
        if status == 401 { return .server(status: status, code: code, message: "Please sign in again.") }
        return .server(status: status, code: code, message: message)
    }
}
