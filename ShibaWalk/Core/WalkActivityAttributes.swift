import ActivityKit
import Foundation

struct WalkActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let clockStart: Date
        let pausedSeconds: Int?
        let distanceMeters: Double
    }

    let recordingID: UUID
    let hiking: Bool
    let polish: Bool
}
