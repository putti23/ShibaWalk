import Foundation
#if HEALTHKIT_ENABLED
import CoreLocation
import HealthKit
#endif

@MainActor
final class AppleFitness {
    #if HEALTHKIT_ENABLED
    private enum Failure: Error { case workoutMissing, permission }

    private let store = HKHealthStore()
    private let workoutType = HKObjectType.workoutType()
    private let routeType = HKSeriesType.workoutRoute()
    private let distanceType = HKQuantityType(.distanceWalkingRunning)

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    func authorize() async throws {
        try await store.requestAuthorization(toShare: [workoutType, routeType, distanceType],
                                             read: [workoutType, routeType])
        guard store.authorizationStatus(for: workoutType) == .sharingAuthorized,
              store.authorizationStatus(for: routeType) == .sharingAuthorized,
              store.authorizationStatus(for: distanceType) == .sharingAuthorized else { throw Failure.permission }
    }

    func export(_ walk: Walk, update: (FitnessExport) throws -> Void) async throws {
        let identifier = "pl.shibawalk.fitness." + walk.id.uuidString.lowercased()
        let id = HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: [identifier])
        let ownQuery = HKSampleQueryDescriptor(predicates: [.workout(id)], sortDescriptors: [], limit: 1)
        let workout: HKWorkout
        if let prior = try await ownQuery.result(for: store).first {
            workout = prior
        } else {
            // An acknowledged workout might have been removed in Health after it was saved.
            if walk.fitnessExport == .workoutSaved {
                try update(.saved)
                return
            }
            if try await existingWorkout(matching: walk) {
                try update(.alreadyRecorded)
                return
            }
            try Task.checkCancellation()
            workout = try await saveWorkout(walk, identifier: identifier)
        }
        try update(.workoutSaved)
        try Task.checkCancellation()
        try await saveRoute(walk, workout: workout, identifier: identifier + ".route")
        try update(.saved)
    }

    private func existingWorkout(matching walk: Walk) async throws -> Bool {
        guard walk.distance > 0 else { return false }
        let period = HKQuery.predicateForSamples(withStart: walk.started, end: walk.ended)
        let query = HKSampleQueryDescriptor(predicates: [.workout(period)], sortDescriptors: [])
        return try await query.result(for: store).contains { candidate in
            guard candidate.sourceRevision.source.bundleIdentifier != Bundle.main.bundleIdentifier,
                  [.walking, .hiking].contains(candidate.workoutActivityType),
                  let distance = candidate.statistics(for: distanceType)?.sumQuantity()?.doubleValue(for: .meter()),
                  distance > 0 else { return false }
            let overlap = min(candidate.endDate, walk.ended).timeIntervalSince(max(candidate.startDate, walk.started))
            let longer = max(candidate.endDate.timeIntervalSince(candidate.startDate), walk.ended.timeIntervalSince(walk.started))
            return longer > 0 && overlap >= longer * 0.9 && min(distance, walk.distance) >= max(distance, walk.distance) * 0.85
        }
    }

    private func saveWorkout(_ walk: Walk, identifier: String) async throws -> HKWorkout {
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = walk.kind == .walk ? .walking : .hiking
        configuration.locationType = .outdoor

        let builder = HKWorkoutBuilder(healthStore: store, configuration: configuration, device: .local())
        do {
            try await builder.beginCollection(at: walk.started)
            try await builder.addMetadata([HKMetadataKeySyncIdentifier: identifier, HKMetadataKeySyncVersion: 1])
            let endDate = walk.exportEnd
            let events = walk.exportPauses.flatMap { pause -> [HKWorkoutEvent] in
                guard pause.started >= walk.started, pause.started < endDate else { return [] }
                var marks = [HKWorkoutEvent(type: .pause, dateInterval: DateInterval(start: pause.started, duration: 0), metadata: nil)]
                if let end = pause.ended, end > pause.started, end < endDate {
                    marks.append(HKWorkoutEvent(type: .resume, dateInterval: DateInterval(start: end, duration: 0), metadata: nil))
                }
                return marks
            }
            if !events.isEmpty { try await builder.addWorkoutEvents(events) }
            if walk.distance > 0 {
                let distance = HKQuantitySample(type: distanceType, quantity: HKQuantity(unit: .meter(), doubleValue: walk.distance),
                                                start: walk.started, end: endDate)
                try await builder.addSamples([distance])
            }
            try Task.checkCancellation()
            try await builder.endCollection(at: endDate)
            guard let workout = try await builder.finishWorkout() else { throw Failure.workoutMissing }
            return workout
        } catch {
            builder.discardWorkout()
            throw error
        }
    }

    private func saveRoute(_ walk: Walk, workout: HKWorkout, identifier: String) async throws {
        guard !walk.points.isEmpty else { return }
        let routeQuery = HKSampleQueryDescriptor(predicates: [.workoutRoute(HKQuery.predicateForObjects(from: workout))],
                                                sortDescriptors: [], limit: 1)
        if try await !routeQuery.result(for: store).isEmpty { return }

        let route = HKWorkoutRouteBuilder(healthStore: store, device: .local())
        let points = walk.exportPoints(until: workout.endDate)
        for start in stride(from: 0, to: points.count, by: 500) {
            try Task.checkCancellation()
            let locations = points[start..<min(points.count, start + 500)].map { point in
                CLLocation(coordinate: CLLocationCoordinate2D(latitude: point.coordinate.latitude, longitude: point.coordinate.longitude),
                           altitude: point.altitude ?? 0, horizontalAccuracy: point.accuracy,
                           verticalAccuracy: -1, timestamp: point.date)
            }
            try await route.insertRouteData(locations)
        }
        try Task.checkCancellation()
        _ = try await route.finishRoute(with: workout, metadata: [HKMetadataKeySyncIdentifier: identifier, HKMetadataKeySyncVersion: 1])
    }
    #else
    let isAvailable = false
    func authorize() async throws {}
    func export(_ walk: Walk, update: (FitnessExport) throws -> Void) async throws {}
    #endif
}
