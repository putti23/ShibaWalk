import ActivityKit
import Foundation
import OSLog

@MainActor
final class WalkLiveActivity {
    private static let log = Logger(subsystem: "pl.shibawalk.personal", category: "live-activity")
    private var activity: Activity<WalkActivityAttributes>?
    private var lastAttempt: UUID?

    func update(_ draft: Recording?, canStart: Bool) {
        let active = Activity<WalkActivityAttributes>.activities
        for stale in active where stale.attributes.recordingID != draft?.id {
            Task { await stale.end(nil, dismissalPolicy: .immediate) }
        }
        guard let draft else {
            activity = nil
            lastAttempt = nil
            return
        }

        let now = Date()
        let seconds = draft.elapsed(at: now)
        let state = WalkActivityAttributes.ContentState(
            clockStart: now.addingTimeInterval(-seconds),
            pausedSeconds: draft.isPaused ? Int(seconds) : nil,
            distanceMeters: draft.distance
        )
        let content = ActivityContent(state: state, staleDate: nil)
        activity = active.first { $0.attributes.recordingID == draft.id }
        if let activity {
            lastAttempt = draft.id
            let previous = activity.content.state
            guard abs(previous.distanceMeters - state.distanceMeters) >= 10
                || previous.pausedSeconds != state.pausedSeconds else { return }
            Task { await activity.update(content) }
        } else if canStart && lastAttempt != draft.id && ActivityAuthorizationInfo().areActivitiesEnabled {
            do {
                activity = try Activity.request(
                    attributes: WalkActivityAttributes(recordingID: draft.id, hiking: draft.kind == .hike,
                                                       polish: AppLanguage.isPolish),
                    content: content, pushType: nil
                )
                lastAttempt = draft.id
            } catch {
                Self.log.error("Unable to start a Live Activity: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
