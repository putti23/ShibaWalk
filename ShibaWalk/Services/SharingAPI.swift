import Foundation
import Security

struct SharingConfiguration {
    let url: URL
    let publishableKey: String
    let adminPublicKey: Data

    static func fromBundle() -> Self? {
        let bundle = Bundle.main
        guard let address = bundle.object(forInfoDictionaryKey: "SharingURL") as? String,
              let url = URL(string: address), url.scheme == "https", url.host != nil, url.user == nil,
              url.query == nil, url.fragment == nil, url.path.isEmpty || url.path == "/",
              let key = bundle.object(forInfoDictionaryKey: "SharingPublishableKey") as? String,
              key.hasPrefix("sb_publishable_"),
              let publicKey = bundle.object(forInfoDictionaryKey: "SharingAdminPublicKey") as? String,
              let publicData = Data(base64Encoded: publicKey), publicData.count == 32 else { return nil }
        return Self(url: url, publishableKey: key, adminPublicKey: publicData)
    }

    func reviewConfiguration() -> Self? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "SharingReviewAdminPublicKey") as? String,
              let reviewKey = Data(base64Encoded: value), reviewKey.count == 32,
              reviewKey != adminPublicKey else { return nil }
        return Self(url: url, publishableKey: publishableKey, adminPublicKey: reviewKey)
    }
}

struct SharingSession: Codable {
    struct User: Codable { let id: UUID }
    let accessToken: String
    let refreshToken: String
    let expiresAt: TimeInterval
    let user: User

    private enum CodingKeys: String, CodingKey { case accessToken, refreshToken, expiresAt, user }
    private enum APIKeys: String, CodingKey { case expiresIn }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = try data.decode(String.self, forKey: .accessToken)
        refreshToken = try data.decode(String.self, forKey: .refreshToken)
        user = try data.decode(User.self, forKey: .user)
        if let absolute = try data.decodeIfPresent(TimeInterval.self, forKey: .expiresAt) {
            expiresAt = absolute
        } else {
            let lifetime = try decoder.container(keyedBy: APIKeys.self).decode(TimeInterval.self, forKey: .expiresIn)
            expiresAt = Date().timeIntervalSince1970 + lifetime
        }
    }
}

struct SharingGroup: Codable, Identifiable, Hashable {
    let id: UUID
    let personal: Bool
    let keyHash: String
    let primaryProfile: Bool?
    let name: String?
    let revision: Int64?
    let archived: Bool?

    var label: String { name ?? AppLanguage.text(personal ? "Mój pies" : "Udostępniony pies") }
}

struct DogProfile: Decodable {
    struct Caregiver: Decodable, Identifiable {
        let id: UUID
        let name: String
    }

    let name: String?
    let description: String
    let photo: Data?
    let caregivers: [Caregiver]
}

struct SharingRow: Codable, Identifiable {
    let id: UUID
    let dogId: UUID
    let author: UUID?
    let displayName: String
    let ciphertext: String?
    let revision: Int64
    let deleted: Bool
    let hidden: Bool?
    let duplicate: Bool?

    var assignment: WalkSharingAssignment? {
        author.map { WalkSharingAssignment(dog: dogId, author: $0) }
    }
}

struct SharingAdminStats: Decodable {
    let accounts: Int?
    let activeAccounts: Int?
    let publicRoutes: Int?
    let groups: Int
    let activeGroups: Int
    let sharedGroups: Int
    let walks: Int
    let recentWalks: Int
    let distance: Double
    let averageElapsed: Double
}

struct SharingAdminWalk: Decodable, Identifiable {
    var id: String { "\(dogId.uuidString)/\(walkId.uuidString)" }
    let walkId: UUID
    let dogId: UUID

    enum CodingKeys: String, CodingKey {
        case walkId = "id"
        case dogId, uploadedAt, distanceMeters, elapsedSeconds
    }
    let uploadedAt: String
    let distanceMeters: Double
    let elapsedSeconds: Double

    var uploaded: Date? {
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return precise.date(from: uploadedAt) ?? ISO8601DateFormatter().date(from: uploadedAt)
    }
}

struct SharingAdminRoute: Decodable {
    let id: UUID
    let dogId: UUID
    let author: UUID
    let ciphertext: String
    let adminKeyEnvelope: String
}

final class SharingAPI: NSObject, URLSessionTaskDelegate {
    let configuration: SharingConfiguration
    private lazy var network = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)

    init(_ configuration: SharingConfiguration) {
        self.configuration = configuration
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }

    func signIn(token: String, nonce: String) async throws -> SharingSession {
        try decode(await post("auth/v1/token", query: [URLQueryItem(name: "grant_type", value: "id_token")],
                              body: ["provider": "apple", "id_token": token, "nonce": nonce]))
    }

    func signIn(email: String, password: String) async throws -> SharingSession {
        try decode(await post("auth/v1/token", query: [URLQueryItem(name: "grant_type", value: "password")],
                              body: ["email": email, "password": password]))
    }

    func refresh(_ session: SharingSession) async throws -> SharingSession {
        try decode(await post("auth/v1/token", query: [URLQueryItem(name: "grant_type", value: "refresh_token")],
                              body: ["refresh_token": session.refreshToken]))
    }

    func deleteAccount(code: String, identityToken: String, nonce: String, session: SharingSession) async throws {
        _ = try await post("functions/v1/delete-sharing-account", session: session,
                           body: ["code": code, "identity_token": identityToken, "nonce": nonce])
    }

    func call<T: Decodable>(_ name: String, _ session: SharingSession, _ args: [String: Any] = [:]) async throws -> T {
        try decode(await post("rest/v1/rpc/sharing_" + name, session: session, body: args))
    }

    func change(_ name: String, _ session: SharingSession, _ args: [String: Any]) async throws {
        _ = try await post("rest/v1/rpc/sharing_" + name, session: session, body: args)
    }

    @MainActor
    func discover<T: Decodable>(_ name: String, _ session: SharingSession, _ args: [String: Any]) async throws -> T {
        try decode(await post("rest/v1/rpc/discovery_" + name, session: session, body: args))
    }

    func changeDiscovery(_ name: String, _ session: SharingSession, _ args: [String: Any]) async throws {
        _ = try await post("rest/v1/rpc/discovery_" + name, session: session, body: args)
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: data)
    }

    private func post(_ path: String, query: [URLQueryItem]? = nil, session: SharingSession? = nil,
                      body: [String: Any]) async throws -> Data {
        guard var url = URLComponents(url: configuration.url.appending(path: path), resolvingAgainstBaseURL: false) else {
            throw SharingError.unavailable
        }
        url.queryItems = query
        guard let endpoint = url.url else { throw SharingError.unavailable }

        var request = URLRequest(url: endpoint)
        request.timeoutInterval = 30
        request.httpMethod = "POST"
        request.setValue(configuration.publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let session { request.setValue("Bearer " + session.accessToken, forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await network.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SharingError.server }
        switch http.statusCode {
        case 200...299: return data
        case 401: throw SharingError.invalidSession
        case 403: throw SharingError.denied
        case 404 where path.hasPrefix("rest/v1/rpc/"):
            struct ErrorResponse: Decodable { let code: String }
            if (try? decode(data) as ErrorResponse)?.code == "PGRST202" { throw SharingError.unsupported }
            throw SharingError.server
        case 400 where path == "auth/v1/token" && ["password", "refresh_token"].contains(query?.first?.value ?? ""):
            throw SharingError.invalidSession
        default: throw SharingError.server
        }
    }
}

enum SharingKeychain {
    private static func query(_ name: String, sync: Bool) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "ShibaWalk.Sharing",
         kSecAttrAccount as String: name, kSecAttrSynchronizable as String: sync]
    }

    static func read(_ name: String, sync: Bool = false) -> Data? {
        var request = query(name, sync: sync)
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    static func write(_ data: Data, to name: String, sync: Bool = false) throws {
        let request = query(name, sync: sync)
        let value = [kSecValueData as String: data]
        var status = SecItemUpdate(request as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var item = request
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = sync ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    static func erase(_ name: String, sync: Bool = false) {
        SecItemDelete(query(name, sync: sync) as CFDictionary)
    }
}
