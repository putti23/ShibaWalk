import CryptoKit
import Foundation

@main
struct SharingCryptoCheck {
    static func main() throws {
        let admin = Curve25519.KeyAgreement.PrivateKey()
        let group = UUID()
        let key = SharingCrypto.randomBytes()
        let envelope = try SharingCrypto.wrapForAdmin(key, dog: group, publicKey: admin.publicKey.rawRepresentation)
        precondition(envelope.count == 124)
        let opened = try SharingCrypto.unwrapForAdmin(envelope, dog: group, privateKey: admin.rawRepresentation)
        precondition(opened == key)
        do {
            _ = try SharingCrypto.unwrapForAdmin(envelope, dog: UUID(), privateKey: admin.rawRepresentation)
            fatalError("Envelope accepted under a different group")
        } catch {}

        let invite = SharingInvite(dog: group, key: key)
        let scanned = try SharingInvite(code: invite.code())
        precondition(scanned.key == key && scanned.dog == group && scanned.token == invite.token)
        let reviewHost = "review-demo.supabase.co"
        let review = try SharingInvite(code: SharingInvite(dog: group, key: key, reviewProjectHost: reviewHost).code())
        precondition(scanned.version == 1 && scanned.belongs(toReviewProject: nil))
        precondition(!scanned.belongs(toReviewProject: reviewHost))
        precondition(review.version == 2 && review.belongs(toReviewProject: reviewHost))
        precondition(!review.belongs(toReviewProject: nil) && !review.belongs(toReviewProject: "other.supabase.co"))

        let now = Date()
        let point = RoutePoint(date: now, coordinate: Coordinate(latitude: 50, longitude: 20), altitude: 100, accuracy: 3)
        let walk = Walk(id: UUID(), kind: .walk, started: now, ended: now.addingTimeInterval(600), points: [point],
                        uploadMinimumMinutes: 10, stravaID: 12345, athleteID: 23456)
        let owner = WalkSharingAssignment(dog: group, author: UUID())
        let legacy = Data("""
        {"dog":"\(owner.dog.uuidString)","author":"\(owner.author.uuidString)"}
        """.utf8)
        let legacyAssignment = try JSONDecoder().decode(WalkSharingAssignment.self, from: legacy)
        precondition(legacyAssignment == owner && legacyAssignment.historical == nil)
        let imported = WalkSharingAssignment(dog: owner.dog, author: owner.author, historical: true)
        let roundTrip = try JSONDecoder().decode(WalkSharingAssignment.self, from: JSONEncoder().encode(imported))
        precondition(roundTrip.historical == true)
        let encrypted = try SharingCrypto.encrypt(walk, assignment: owner, key: key)
        let decoded = try SharingCrypto.decrypt(encrypted, id: walk.id, assignment: owner, key: key)
        precondition(decoded.points == walk.points && decoded.elapsed == walk.elapsed)
        precondition(decoded.stravaID == nil && decoded.athleteID == nil)
        precondition(!decoded.hasEditedMetrics)

        var edited = walk
        edited.editedElapsed = 900
        edited.editedDistance = 1_750
        let restored = try JSONDecoder().decode(Walk.self, from: JSONEncoder().encode(edited))
        precondition(restored.hasEditedMetrics && restored.elapsed == 900 && restored.distance == 1_750)
        precondition(restored.stravaID == walk.stravaID && restored.points == walk.points)
        let editedCiphertext = try SharingCrypto.encrypt(edited, assignment: owner, key: key)
        let received = try SharingCrypto.decrypt(editedCiphertext, id: edited.id, assignment: owner, key: key)
        precondition(received.elapsed == 900 && received.distance == 1_750)
        precondition(received.points == walk.points && received.ended == walk.ended)
        precondition(received.exportEnd == now.addingTimeInterval(900))
        precondition(received.exportIntervals.reduce(0) { $0 + $1.duration } == 900)

        let noGPS = Walk(id: UUID(), kind: .walk, started: now, ended: now, points: [],
                         uploadMinimumMinutes: 10, editedElapsed: 1_200, editedDistance: 1_900)
        precondition(noGPS.canSync && noGPS.exportPoints(until: noGPS.exportEnd).isEmpty)
        precondition(noGPS.exportIntervals.first?.duration == 1_200)
        for (id, assignment, testKey) in [(UUID(), owner, key),
                                        (walk.id, WalkSharingAssignment(dog: group, author: UUID()), key),
                                        (walk.id, owner, SharingCrypto.randomBytes())] {
            do {
                _ = try SharingCrypto.decrypt(encrypted, id: id, assignment: assignment, key: testKey)
                fatalError("Ciphertext opened with a mismatched walk, author or key")
            } catch {}
        }
        print("Route encryption, invite, admin envelope and authentication checks passed.")
    }
}
