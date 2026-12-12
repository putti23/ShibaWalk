import Compression
import CryptoKit
import Foundation

struct WalkSharingAssignment: Codable, Equatable {
    let dog: UUID
    let author: UUID
    let historical: Bool?

    init(dog: UUID, author: UUID, historical: Bool = false) {
        self.dog = dog
        self.author = author
        self.historical = historical ? true : nil
    }
}

struct SharingInvite: Codable {
    let version: Int
    let dog: UUID
    let token: String
    let key: Data
    let reviewProjectHost: String?

    func code() throws -> String {
        try "shibawalk-group:" + JSONEncoder().encode(self).base64EncodedString()
    }

    init(dog: UUID, key: Data, reviewProjectHost: String? = nil) {
        self.version = reviewProjectHost == nil ? 1 : 2
        self.dog = dog
        self.token = SharingCrypto.randomBytes().base64EncodedString()
        self.key = key
        self.reviewProjectHost = reviewProjectHost
    }

    init(code: String) throws {
        let prefix = "shibawalk-group:"
        guard code.count <= 600, code.hasPrefix(prefix),
              let data = Data(base64Encoded: String(code.dropFirst(prefix.count))) else {
            throw SharingError.invalidInvite
        }
        let invite = try JSONDecoder().decode(Self.self, from: data)
        guard invite.version == (invite.reviewProjectHost == nil ? 1 : 2), invite.key.count == 32,
              Data(base64Encoded: invite.token)?.count == 32 else { throw SharingError.invalidInvite }
        self = invite
    }

    func belongs(toReviewProject host: String?) -> Bool { reviewProjectHost == host }
}

enum SharingError: Error {
    case unavailable, unsupported, invalidSession, invalidInvite, missingKey, invalidPayload, denied, server
}

enum SharingCrypto {
    private struct Payload: Codable {
        let kind: ActivityKind
        let started: Date
        let ended: Date
        let points: [RoutePoint]
        let pauses: [RecordingPause]?
        let editedElapsed: TimeInterval?
        let editedDistance: Double?

        init(walk: Walk) {
            kind = walk.kind
            started = walk.started
            ended = walk.ended
            points = walk.points
            pauses = walk.pauses
            editedElapsed = walk.editedElapsed
            editedDistance = walk.editedDistance
        }
    }

    static func randomBytes() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func context(dog: UUID) -> Data {
        Data("ShibaWalk/admin-key/v1/\(dog.uuidString.lowercased())".utf8)
    }

    private static func context(walk: UUID, assignment: WalkSharingAssignment) -> Data {
        Data("ShibaWalk/walk/v1/\(assignment.dog.uuidString)/\(walk.uuidString)/\(assignment.author.uuidString)".lowercased().utf8)
    }

    static func wrapForAdmin(_ groupKey: Data, dog: UUID, publicKey: Data) throws -> String {
        let recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey)
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let context = context(dog: dog)
        let key = try ephemeral.sharedSecretFromKeyAgreement(with: recipient)
            .hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: context, outputByteCount: 32)
        guard let sealed = try AES.GCM.seal(groupKey, using: key, authenticating: context).combined else {
            throw SharingError.invalidPayload
        }
        return (ephemeral.publicKey.rawRepresentation + sealed).base64EncodedString()
    }

    static func unwrapForAdmin(_ envelope: String, dog: UUID, privateKey: Data) throws -> Data {
        guard let box = Data(base64Encoded: envelope), box.count == 92 else { throw SharingError.invalidPayload }
        let ephemeral = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: box.prefix(32))
        let recipient = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey)
        let context = context(dog: dog)
        let key = try recipient.sharedSecretFromKeyAgreement(with: ephemeral)
            .hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: context, outputByteCount: 32)
        return try AES.GCM.open(AES.GCM.SealedBox(combined: box.dropFirst(32)), using: key, authenticating: context)
    }

    static func encrypt(_ walk: Walk, assignment: WalkSharingAssignment, key: Data) throws -> String {
        let plain = try JSONEncoder().encode(Payload(walk: walk))
        let compressed = try (plain as NSData).compressed(using: .zlib) as Data
        guard let sealed = try AES.GCM.seal(compressed, using: SymmetricKey(data: key),
                                           authenticating: context(walk: walk.id, assignment: assignment)).combined else {
            throw SharingError.invalidPayload
        }
        return sealed.base64EncodedString()
    }

    static func decrypt(_ ciphertext: String, id: UUID, assignment: WalkSharingAssignment, key: Data) throws -> Walk {
        guard let sealed = Data(base64Encoded: ciphertext) else { throw SharingError.invalidPayload }
        let compressed = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: SymmetricKey(data: key),
                                          authenticating: context(walk: id, assignment: assignment))
        var plain = Data()
        let decoder = try OutputFilter(.decompress, using: .zlib) { data in
            guard let data else { return }
            guard plain.count + data.count <= 64 * 1024 * 1024 else { throw SharingError.invalidPayload }
            plain.append(data)
        }
        try decoder.write(compressed)
        try decoder.finalize()
        let payload = try JSONDecoder().decode(Payload.self, from: plain)
        guard payload.started <= payload.ended,
              payload.editedElapsed.map(Walk.editableElapsed.contains) ?? true,
              payload.editedDistance.map(Walk.editableDistance.contains) ?? true,
              payload.points.allSatisfy({ (-90...90).contains($0.coordinate.latitude) &&
                                         (-180...180).contains($0.coordinate.longitude) &&
                                         $0.distance.isFinite && (0...100_000_000).contains($0.distance) }) else {
            throw SharingError.invalidPayload
        }
        return Walk(id: id, kind: payload.kind, started: payload.started, ended: payload.ended,
                    points: payload.points, uploadMinimumMinutes: nil, pauses: payload.pauses,
                    sharingAssignment: assignment, editedElapsed: payload.editedElapsed,
                    editedDistance: payload.editedDistance)
    }
}
