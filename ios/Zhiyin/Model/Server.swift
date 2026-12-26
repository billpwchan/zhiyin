import CryptoKit
import Foundation
import Security

nonisolated enum Trouble: Error, Equatable {
    case signedOut, offline, server(Int), busy(String)
}

/// The site, spoken to as one signed-in listener.
final class Server {
    static let shared = Server()
    let origin: URL
    private(set) var pass: Pass?
    private let net: URLSession

    nonisolated struct Pass: Codable, Equatable { let token: String, uid: String }

    init() {
        #if DEBUG
        origin = URL(string: UserDefaults.standard.string(forKey: "zy.origin") ?? "https://zhiyin.billpwchan.art")!
        #else
        origin = URL(string: "https://zhiyin.billpwchan.art")!
        #endif
        let c = URLSessionConfiguration.default
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.timeoutIntervalForRequest = 25
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil                        // nothing of theirs stays behind on the phone
        net = URLSession(configuration: c)
        pass = Keychain.read()
        #if DEBUG
        if let uid = UserDefaults.standard.string(forKey: "zy.uid") { pass = Pass(token: "local", uid: uid) }
        if UserDefaults.standard.bool(forKey: "zy.out") { pass = nil }
        #endif
    }

    func signOut() {
        pass = nil
        Keychain.write(nil)
    }
    /// The server forgets the session too.
    func end(_ p: Pass) async {
        var r = URLRequest(url: origin.appending(path: "auth/logout"))
        r.httpMethod = "POST"
        r.setValue("zy=\(p.token)", forHTTPHeaderField: "Cookie")
        _ = try? await net.data(for: r)
    }

    // MARK: asking

    func get<T: Decodable & Sendable>(_ path: String, _ query: [String: String] = [:], as: T.Type = T.self) async throws -> T {
        var u = URLComponents(url: origin.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { u.queryItems = query.map { URLQueryItem(name: $0, value: $1) } }
        return try await send(URLRequest(url: u.url!))
    }

    @discardableResult
    func post<T: Decodable & Sendable>(_ path: String, _ body: [String: Any?], as: T.Type = T.self) async throws -> T {
        var r = URLRequest(url: origin.appending(path: path))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body.compactMapValues { $0 })
        return try await send(r)
    }

    private func send<T: Decodable & Sendable>(_ request: URLRequest) async throws -> T {
        try JSONDecoder().decode(T.self, from: await data(request))
    }

    func data(_ request: URLRequest) async throws -> Data {
        var r = request
        r.setValue("Zhiyin-iOS/0.1", forHTTPHeaderField: "User-Agent")
        r.setValue(Locale.preferredLanguages.first ?? "zh-Hans", forHTTPHeaderField: "Accept-Language")
        if let pass {
            r.setValue("zy=\(pass.token)", forHTTPHeaderField: "Cookie")
            r.setValue(pass.uid, forHTTPHeaderField: "X-Zhiyin-Uid")
        }
        let (d, resp): (Data, URLResponse)
        do { (d, resp) = try await net.data(for: r) } catch is CancellationError { throw CancellationError() } catch let e as URLError {
            if e.code == .cancelled { throw CancellationError() }
            throw Trouble.offline
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 409 && String(decoding: d, as: UTF8.self).contains("account-changed") { throw Trouble.signedOut }
        guard (200 ..< 300).contains(code) else {
            let said = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["detail"] as? String
            if code == 503 || code == 409, let said { throw Trouble.busy(said) }
            throw Trouble.server(code)
        }
        return d
    }

    // MARK: signing in (server.app_door): a secret stays here, its hash goes with the browser sheet

    struct Door { let secret: String, url: URL }

    func door() -> Door {
        let secret = Data((0 ..< 48).map { _ in UInt8.random(in: 0 ... 255) }).url64
        let hash = Data(SHA256.hash(data: Data(secret.utf8))).url64
        return Door(secret: secret, url: origin.appending(path: "auth/app").appending(queryItems: [.init(name: "c", value: hash)]))
    }

    func enter(_ back: URL, _ door: Door) async throws {
        guard let code = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value else { throw Trouble.server(400) }
        let p: Pass = try await post("auth/app/token", ["code": code, "v": door.secret])
        pass = p
        Keychain.write(p)
    }
}

nonisolated struct Nothing: Decodable, Sendable {}

extension Data {
    var url64: String { base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "") }
}

enum Keychain {
    private static let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "art.billpwchan.zhiyin", kSecAttrAccount: "pass"]

    static func read() -> Server.Pass? {
        var out: CFTypeRef?
        let q = query.merging([kSecReturnData: true]) { $1 }
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(Server.Pass.self, from: d)
    }
    static func write(_ p: Server.Pass?) {
        SecItemDelete(query as CFDictionary)
        guard let p, let d = try? JSONEncoder().encode(p) else { return }
        SecItemAdd(query.merging([kSecValueData: d, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock]) { $1 } as CFDictionary, nil)
    }
}
