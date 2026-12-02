import Foundation
#if HEALTHKIT_ENABLED
import HealthKit
#endif

@MainActor
final class HeartRate {
    #if HEALTHKIT_ENABLED
    private let store = HKHealthStore()
    private let type = HKQuantityType(.heartRate)
    private let unit = HKUnit.count().unitDivided(by: .minute())

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    func authorize() async throws {
        try await store.requestAuthorization(toShare: [], read: [type])
    }

    func samples(for walk: Walk) async -> [HeartSample] {
        let period = HKQuery.predicateForSamples(withStart: walk.started, end: walk.ended,
                                                 options: .strictStartDate)
        let query = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: type, predicate: period)],
            sortDescriptors: [SortDescriptor(\HKQuantitySample.startDate)]
        )
        guard let values = try? await query.result(for: store) else { return [] }
        return values.compactMap { sample in
            let bpm = sample.quantity.doubleValue(for: unit)
            guard (1...254).contains(bpm) else { return nil }
            return HeartSample(date: sample.startDate, bpm: Int(bpm.rounded()))
        }
    }
    #else
    let isAvailable = false
    func authorize() async throws {}
    func samples(for walk: Walk) async -> [HeartSample] { [] }
    #endif
}
