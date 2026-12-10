import AuthenticationServices
import Foundation
import Security
import UIKit

@MainActor
final class Strava: NSObject, ASWebAuthenticationPresentationContextProviding {
    struct Credentials: Codable {
        let clientID: String
        let clientSecret: String
        var token: Token
        var allowsActivityEditing: Bool?
    }

    struct Token: Codable {
        let accessToken: String
        let refreshToken: String
        let expiresAt: Int
        let athlete: Athlete?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiresAt = "expires_at"
            case athlete
        }
    }

    struct Athlete: Codable { let id: Int64 }

    private struct TokenFault: Decodable {
        struct Detail: Decodable { let field: String? }

        let error: String?
        let errors: [Detail]?

        var explanation: String? {
            let fields = errors?.compactMap(\.field) ?? []
            if fields.contains("client_secret") {
                return AppLanguage.text("Strava odrzuciła Client Secret. Skopiuj go z wiersza Client secret w panelu API.")
            }
            if fields.contains("client_id") {
                return AppLanguage.text("Strava odrzuciła Client ID. Skopiuj identyfikator klienta z panelu API.")
            }
            if fields.contains("code") || error == "invalid_grant" {
                return AppLanguage.text("Strava odrzuciła kod logowania. Zacznij połączenie od przycisku „Połącz ze Strava”.")
            }
            if error == "invalid_client" {
                return AppLanguage.text("Strava odrzuciła dane klienta. Sprawdź Client ID i Client Secret w panelu API.")
            }
            return nil
        }
    }

    struct Upload: Decodable {
        let id: Int64?
        let idString: String?
        let activityID: Int64?
        let error: String?

        enum CodingKeys: String, CodingKey {
            case id, error
            case idString = "id_str"
            case activityID = "activity_id"
        }

        var jobID: String? { idString ?? id.map(String.init) }
    }

    enum Failure: LocalizedError {
        case configuration, authentication, scope, missingMuteScope, muteNotConfirmed, disconnected, wrongAthlete
        case request(Int), tokenExchange(Int, String?), processing(String), invalidResponse, keychain(OSStatus)

        var errorDescription: String? {
            switch self {
            case .configuration: return AppLanguage.text("Wpisz numeryczny Client ID oraz Client Secret z panelu Strava.")
            case .authentication: return AppLanguage.text("Logowanie do Strava nie powiodło się. Spróbuj ponownie.")
            case .scope: return AppLanguage.text("Podczas logowania zezwól aplikacji na zapisywanie aktywności.")
            case .missingMuteScope: return AppLanguage.text("Połącz ponownie Stravę i zezwól na odczyt aktywności, aby je wyciszać.")
            case .muteNotConfirmed: return AppLanguage.text("Strava nie potwierdziła wyciszenia.")
            case .disconnected: return AppLanguage.text("Połącz konto Strava w ustawieniach.")
            case .wrongAthlete: return AppLanguage.text("Połącz konto Strava, z którego rozpoczęto wysyłkę tej aktywności.")
            case .request(401), .request(403): return AppLanguage.text("Strava odrzuciła dostęp. Połącz konto ponownie.")
            case .request(429): return AppLanguage.text("Osiągnięto limit Strava. Spróbuj ponownie później.")
            case .request(let code): return AppLanguage.text("Strava zwróciła błąd HTTP %lld.", Int(code))
            case .tokenExchange(let status, let detail):
                let fallback = AppLanguage.text("Strava odrzuciła wymianę kodu logowania.")
                return "\(detail ?? fallback) (HTTP \(status))"
            case .processing(let message): return message
            case .invalidResponse: return AppLanguage.text("Strava zwróciła nieoczekiwaną odpowiedź.")
            case .keychain(let status): return AppLanguage.text("Pęk kluczy jest niedostępny (%lld).", Int(status))
            }
        }

        var retryable: Bool {
            if case .request(let code) = self { return (500...599).contains(code) }
            return false
        }
    }

    private let callback = URL(string: "shibawalk://localhost/oauth/strava")!
    private let api = URL(string: "https://www.strava.com/api/v3/")!
    private let tokenEndpoint = URL(string: "https://www.strava.com/oauth/token")!
    private let keychainQuery: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "ShibaWalk.Strava",
        kSecAttrAccount as String: "credentials"
    ]
    private let network: URLSession
    private var authSession: ASWebAuthenticationSession?
    private var authAttempt: UUID?
    private(set) var credentials: Credentials?
    var connected: Bool { credentials != nil }
    var canMute: Bool { credentials?.allowsActivityEditing == true }
    var athleteID: Int64? { credentials?.token.athlete?.id }

    override init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        network = URLSession(configuration: configuration)
        super.init()
        reloadCredentials()
    }

    func reloadCredentials() {
        var query = keychainQuery
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data {
            credentials = try? JSONDecoder().decode(Credentials.self, from: data)
        }
    }

    func enableMuting() async throws {
        guard let credentials else { throw Failure.disconnected }
        try await connect(clientID: credentials.clientID, clientSecret: credentials.clientSecret,
                          forMuting: true, expectedAthlete: credentials.token.athlete?.id)
    }

    func connect(clientID: String, clientSecret: String, forMuting: Bool = false, expectedAthlete: Int64? = nil) async throws {
        let clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let number = Int64(clientID), number > 0, !clientSecret.isEmpty else {
            throw Failure.configuration
        }

        let state = UUID().uuidString
        var authURL = URLComponents(string: "https://www.strava.com/oauth/mobile/authorize")!
        authURL.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: callback.absoluteString),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "approval_prompt", value: "force"),
            URLQueryItem(name: "scope", value: forMuting ? "activity:write,activity:read" : "activity:write"),
            URLQueryItem(name: "state", value: state)
        ]

        let result = try await authenticate(authURL.url!)
        guard result.scheme == callback.scheme, result.host == callback.host,
              result.path == callback.path,
              let items = URLComponents(url: result, resolvingAgainstBaseURL: false)?.queryItems,
              items.first(where: { $0.name == "state" })?.value == state,
              let code = items.first(where: { $0.name == "code" })?.value else {
            throw Failure.authentication
        }
        let scopes = (items.first(where: { $0.name == "scope" })?.value ?? "")
            .split(whereSeparator: { $0 == "," || $0.isWhitespace })
        guard scopes.contains("activity:write") else { throw Failure.scope }
        let allowsEditing = scopes.contains("activity:read") || scopes.contains("activity:read_all")
        if forMuting && !allowsEditing { throw Failure.missingMuteScope }

        let token = try await exchange([
            "client_id": clientID, "client_secret": clientSecret,
            "code": code, "grant_type": "authorization_code"
        ])
        guard let athlete = token.athlete else { throw Failure.invalidResponse }
        if let expectedAthlete, athlete.id != expectedAthlete { throw Failure.wrongAthlete }
        try store(Credentials(clientID: clientID, clientSecret: clientSecret, token: token, allowsActivityEditing: allowsEditing))
    }

    func disconnect() throws {
        let status = SecItemDelete(keychainQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain(status) }
        credentials = nil
    }

    func createUpload(walk: Walk, file: Data) async throws -> Upload {
        let boundary = "ShibaWalk-\(UUID().uuidString)"
        var body = Data()
        let fields = [("name", walk.stravaTitle ?? walk.kind.title), ("data_type", "fit"), ("external_id", walk.externalID)]
        for (name, value) in fields {
            body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
        }
        let disposition = "Content-Disposition: form-data; name=\"file\"; filename=\"\(walk.externalID)\""
        body.append(contentsOf: "--\(boundary)\r\n\(disposition)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        body.append(file)
        body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)
        var request = URLRequest(url: api.appendingPathComponent("uploads"))
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return try await performAuthorized(request)
    }

    func muteActivity(_ id: Int64) async throws {
        guard canMute else { throw Failure.missingMuteScope }
        struct Mute: Codable {
            let hideFromHome: Bool
            enum CodingKeys: String, CodingKey { case hideFromHome = "hide_from_home" }
        }
        let url = api.appendingPathComponent("activities").appendingPathComponent(String(id))
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(Mute(hideFromHome: true))

        let (data, response) = try await network.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw Failure.request(http.statusCode) }
        guard (try? JSONDecoder().decode(Mute.self, from: data))?.hideFromHome == true else {
            throw Failure.muteNotConfirmed
        }
    }

    func checkUpload(_ id: String) async throws -> Upload {
        let url = api.appendingPathComponent("uploads").appendingPathComponent(id)
        return try await performAuthorized(URLRequest(url: url))
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }

    private func authenticate(_ url: URL) async throws -> URL {
        let attempt = UUID()
        authAttempt = attempt
        defer {
            authAttempt = nil
            authSession = nil
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callback.scheme) { [weak self] url, error in
                Task { @MainActor in
                    guard self?.authAttempt == attempt else { return }
                    self?.authAttempt = nil
                    if let url { continuation.resume(returning: url) }
                    else { continuation.resume(throwing: error ?? Failure.authentication) }
                }
            }
            session.presentationContextProvider = self
            authSession = session
            if !session.start() {
                authAttempt = nil
                continuation.resume(throwing: Failure.authentication)
            }
        }
    }

    private func performAuthorized(_ request: URLRequest) async throws -> Upload {
        var request = request
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        let (data, response) = try await network.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        if let upload = try? JSONDecoder().decode(Upload.self, from: data),
           (200..<300).contains(http.statusCode) || upload.jobID != nil || upload.activityID != nil
           || upload.error?.localizedCaseInsensitiveContains("duplicate") == true {
            return upload
        }
        throw Failure.request(http.statusCode)
    }

    private func accessToken() async throws -> String {
        guard var credentials else { throw Failure.disconnected }
        if Double(credentials.token.expiresAt) > Date().timeIntervalSince1970 + 60 {
            return credentials.token.accessToken
        }
        let fresh = try await exchange([
            "client_id": credentials.clientID, "client_secret": credentials.clientSecret,
            "refresh_token": credentials.token.refreshToken, "grant_type": "refresh_token"
        ])
        credentials.token = Token(accessToken: fresh.accessToken, refreshToken: fresh.refreshToken,
                                  expiresAt: fresh.expiresAt, athlete: credentials.token.athlete ?? fresh.athlete)
        try store(credentials)
        return fresh.accessToken
    }

    private func exchange(_ fields: [String: String]) async throws -> Token {
        var request = URLRequest(url: tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let form = try fields.map { key, value in
            guard let encoded = value.addingPercentEncoding(withAllowedCharacters: unreserved) else {
                throw Failure.configuration
            }
            return "\(key)=\(encoded)"
        }.joined(separator: "&")
        request.httpBody = Data(form.utf8)
        let (data, response) = try await network.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            if fields["grant_type"] == "authorization_code" {
                let fault = try? JSONDecoder().decode(TokenFault.self, from: data)
                throw Failure.tokenExchange(http.statusCode, fault?.explanation)
            }
            throw Failure.request(http.statusCode)
        }
        return try JSONDecoder().decode(Token.self, from: data)
    }

    private func store(_ credentials: Credentials) throws {
        let data = try JSONEncoder().encode(credentials)
        let attributes: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(keychainQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var record = keychainQuery
            record[kSecValueData as String] = data
            record[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(record as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        self.credentials = credentials
    }
}
