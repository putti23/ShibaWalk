import Foundation

enum ActivityKind: String, Codable, CaseIterable, Identifiable {
    case walk, hike

    var id: Self { self }
    var title: String { self == .walk ? AppLanguage.text("Spacer") : AppLanguage.text("Wędrówka") }
    var icon: String { self == .walk ? "figure.walk" : "figure.hiking" }
    var defaultStravaTitle: String { self == .walk ? AppLanguage.text("Spacer z psem") : AppLanguage.text("Wędrówka") }
    var fitSport: UInt8 { self == .walk ? 11 : 17 }
}

struct Coordinate: Codable, Equatable {
    var latitude: Double
    var longitude: Double

    func distance(to other: Coordinate) -> Double {
        let radians = Double.pi / 180
        let lat1 = latitude * radians
        let lat2 = other.latitude * radians
        let a = pow(sin((lat2 - lat1) / 2), 2)
            + cos(lat1) * cos(lat2) * pow(sin((other.longitude - longitude) * radians / 2), 2)
        return 12_742_000 * asin(sqrt(min(1, max(0, a))))
    }
}

struct StartZone: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var center: Coordinate
    var radius: Int

    func contains(_ coordinate: Coordinate, accuracy: Double) -> Bool {
        accuracy.isFinite && accuracy >= 0
            && center.distance(to: coordinate) + accuracy <= Double(radius)
    }
}

struct ActivityLogEntry: Codable, Identifiable {
    let id: UUID
    let date: Date
    let event: String

    init(_ event: String) {
        id = UUID()
        date = Date()
        self.event = event
    }
}

struct DetectionSettings: Codable, Equatable {
    var autoStart = false
    var startMinutes = 2
    var startSteps = 50
    var autoFinish = true
    var stopMinutes = 5
    var stopSteps = 20
    var defaultKind: ActivityKind = .walk
    var home: Coordinate?
    var homeRadius = 100
    var finishAtHome = true
    var includeHeartRate = false
    var startZones: [StartZone]?
    var finishZones: [StartZone]?
    var automaticEndEnabled: Bool?
    var stravaSyncEnabled: Bool?

    var automaticEnd: Bool {
        get { automaticEndEnabled ?? true }
        set { automaticEndEnabled = newValue }
    }

    var automaticStrava: Bool {
        get { stravaSyncEnabled ?? true }
        set { stravaSyncEnabled = newValue }
    }
    var walkStravaTitle: String?
    var hikeStravaTitle: String?

    func stravaTitle(for kind: ActivityKind) -> String {
        let custom = (kind == .walk ? walkStravaTitle : hikeStravaTitle)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? kind.defaultStravaTitle : custom
    }

    var needsStartLocation: Bool { home != nil || !(startZones ?? []).isEmpty }

    func permitsAutoStart(at coordinate: Coordinate, accuracy: Double) -> Bool {
        if home != nil, homePosition(at: coordinate, accuracy: accuracy) != .outside { return false }
        let zones = startZones ?? []
        return zones.isEmpty || zones.contains { $0.contains(coordinate, accuracy: accuracy) }
    }

    var startWindow: TimeInterval { Double(startMinutes * 60) }
    var stopWindow: TimeInterval { Double(stopMinutes * 60) }

    enum HomePosition {
        case inside, outside, uncertain
    }

    func homePosition(at coordinate: Coordinate, accuracy: Double) -> HomePosition {
        guard let home, accuracy.isFinite, accuracy >= 0 else { return .uncertain }
        let distance = coordinate.distance(to: home)
        let radius = Double(homeRadius)
        if distance + accuracy <= radius { return .inside }
        if distance - accuracy > radius { return .outside }
        return .uncertain
    }

    func shouldStart(steps: Int) -> Bool { steps >= startSteps }
    func shouldFinish(steps: Int) -> Bool { steps < stopSteps }
}

/// A location event is only an opportunity to query the pedometer. Never use
/// the low-power monitor's coordinates as a zone fix or a recorded route point.
struct AutoStartCheck {
    enum Trigger: String {
        case homeExit = "Autostart. Wyjście ze strefy domu."
        case movement = "Autostart. System zgłosił zmianę położenia."
        case wifiLoss = "Autostart. Utracono połączenie z Wi-Fi."
        case launch = "Autostart. iOS uruchomił aplikację w tle dla lokalizacji."
    }

    let id = UUID()
    let started: Date
    static let retrySeconds = 9
    static let lifetime = 22

    func isValid(at now: Date) -> Bool {
        (0..<Double(Self.lifetime)).contains(now.timeIntervalSince(started))
    }

    static func isFreshFix(_ fix: Date, requested: Date, now: Date) -> Bool {
        fix >= requested && fix <= now && now.timeIntervalSince(requested) < 15
    }

    static func shouldMonitor(armed: Bool, always: Bool, recording: Bool, supported: Bool) -> Bool {
        armed && always && !recording && supported
    }

    enum Decision: Equatable { case wait, checkPosition, start }

    static func decision(settings: DetectionSettings, count: Int, wifi: Bool?,
                         cachedInside: Bool, recheckHome: Bool) -> Decision {
        guard settings.autoStart, settings.shouldStart(steps: count), wifi == false,
              !cachedInside || (recheckHome && settings.home != nil) else { return .wait }
        return settings.needsStartLocation ? .checkPosition : .start
    }
}

enum StepCutoff {
    static func locate(startedAt: Date, windowStart: Date, now: Date, recentCount: Int,
                       count: (Date, Date) async -> Int?) async -> Date? {
        var lower = recentCount > 0 ? windowStart : startedAt
        var upper = recentCount > 0 ? now : windowStart
        if recentCount == 0 && upper > lower {
            guard let earlierCount = await count(lower, upper) else { return nil }
            if earlierCount == 0 { return lower }
        }
        // Core Motion returns interval totals. Narrow the last occupied interval to ten seconds.
        while upper.timeIntervalSince(lower) > 10 {
            let midpoint = lower.addingTimeInterval(upper.timeIntervalSince(lower) / 2)
            guard let right = await count(midpoint, upper) else { return nil }
            if right == 0 { upper = midpoint }
            else { lower = midpoint }
        }
        return upper
    }
}

struct RoutePoint: Codable, Equatable {
    let date: Date
    let coordinate: Coordinate
    let altitude: Double?
    let accuracy: Double
    var distance: Double = 0
}

struct HeartSample: Codable, Equatable {
    let date: Date
    let bpm: Int
}

struct RecordingPause: Codable {
    let started: Date
    var ended: Date?
}

private func recordingIntervals(from start: Date, until end: Date, pauses: [RecordingPause]) -> [DateInterval] {
    guard start < end else { return [] }
    var cursor = start
    var intervals: [DateInterval] = []
    for pause in pauses where pause.started < end {
        let next = max(start, pause.started)
        if cursor < next { intervals.append(DateInterval(start: cursor, end: next)) }
        cursor = max(cursor, min(end, pause.ended ?? end))
    }
    if cursor < end { intervals.append(DateInterval(start: cursor, end: end)) }
    return intervals
}

private func splitRoute(_ points: [RoutePoint], pauses: [RecordingPause]) -> [[RoutePoint]] {
    var remaining = points[...]
    var segments: [[RoutePoint]] = []
    for pause in pauses {
        let segment = remaining.prefix { $0.date < pause.started }
        if !segment.isEmpty { segments.append(Array(segment)) }
        remaining = remaining.dropFirst(segment.count)
    }
    if !remaining.isEmpty { segments.append(Array(remaining)) }
    return segments
}

struct RouteReference: Codable {
    let title: String
    let segments: [[Coordinate]]
}

struct Recording: Codable {
    let id: UUID
    let kind: ActivityKind
    let started: Date
    let automatic: Bool
    var points: [RoutePoint] = []
    var outsideHome = false
    var outsideFinishZones: Set<UUID>?
    var pauses: [RecordingPause]?
    var pendingWiFiFinish: Bool?
    var loggedMissingInitialGPS: Bool?
    var sharingAssignment: WalkSharingAssignment?
    var referenceRoute: RouteReference?
    var dogProfileID: UUID?

    init(id: UUID = UUID(), kind: ActivityKind, started: Date = Date(), automatic: Bool) {
        self.id = id
        self.kind = kind
        self.started = started
        self.automatic = automatic
    }

    var distance: Double { points.last?.distance ?? 0 }

    var awaitsFirstGPSPoint: Bool { automatic && points.isEmpty && loggedMissingInitialGPS != true }

    func firstGPSWarningDelay(at date: Date) -> TimeInterval? {
        guard awaitsFirstGPSPoint, !isPaused else { return nil }
        return max(0, 45 - elapsed(at: date))
    }

    var isPaused: Bool { pauses?.last.map { $0.ended == nil } ?? false }
    var runningSince: Date { pauses?.last?.ended ?? started }
    var routeSegments: [[RoutePoint]] { splitRoute(points, pauses: pauses ?? []) }

    func activeIntervals(until date: Date) -> [DateInterval] {
        recordingIntervals(from: started, until: date, pauses: pauses ?? [])
    }

    func elapsed(at date: Date) -> TimeInterval {
        activeIntervals(until: date).reduce(0) { $0 + $1.duration }
    }

    func automaticFinishFloor(at date: Date) -> Date? {
        if automatic { return started }
        var remaining: TimeInterval = 10 * 60
        for interval in activeIntervals(until: date) {
            if interval.duration >= remaining { return interval.start.addingTimeInterval(remaining) }
            remaining -= interval.duration
        }
        return nil
    }

    mutating func pause(at date: Date) {
        guard !isPaused else { return }
        pauses = (pauses ?? []) + [RecordingPause(started: date)]
    }

    mutating func resume(at date: Date) {
        guard var pauses, let last = pauses.indices.last, pauses[last].ended == nil else { return }
        pauses[last].ended = max(date, pauses[last].started)
        self.pauses = pauses
    }

    mutating func add(_ point: RoutePoint) {
        guard !isPaused, point.date >= runningSince, (0...40).contains(point.accuracy) else { return }
        guard let last = points.last else {
            points.append(point)
            return
        }
        if last.date < runningSince {
            var next = point
            next.distance = last.distance
            points.append(next)
            return
        }
        let seconds = point.date.timeIntervalSince(last.date)
        let meters = last.coordinate.distance(to: point.coordinate)
        // Reject stationary jitter and implausible jumps in pedestrian tracks.
        guard seconds > 0, meters >= max(4, min(last.accuracy, point.accuracy) * 0.6),
              meters <= seconds * 7 + max(last.accuracy, point.accuracy) else { return }
        var measured = point
        measured.distance = last.distance + meters
        points.append(measured)
    }

    mutating func observeHome(_ point: RoutePoint, settings: DetectionSettings) -> Bool {
        guard settings.finishAtHome, let home = settings.home else { return false }
        let distance = point.coordinate.distance(to: home)
        let radius = Double(settings.homeRadius)
        guard (0...min(35, radius / 2)).contains(point.accuracy) else { return false }
        if distance - point.accuracy > radius + 10 { outsideHome = true }
        return outsideHome && distance + point.accuracy <= radius
    }

    mutating func enteredFinishZone(_ point: RoutePoint, zones: [StartZone]) -> StartZone? {
        guard (0...40).contains(point.accuracy) else { return nil }
        var outside = outsideFinishZones ?? []
        for zone in zones {
            let distance = zone.center.distance(to: point.coordinate)
            if distance - point.accuracy > Double(zone.radius) {
                outside.insert(zone.id)
            } else if outside.contains(zone.id), distance + point.accuracy <= Double(zone.radius) {
                outsideFinishZones = outside
                return zone
            }
        }
        let stored = outside.isEmpty ? nil : outside
        if outsideFinishZones != stored { outsideFinishZones = stored }
        return nil
    }

    func finish(at date: Date, minimumUploadMinutes: Int, stravaTitle: String? = nil) -> Walk {
        let end = max(started, date)
        return Walk(id: id, kind: kind, started: started, ended: end,
                    points: points.filter { $0.date <= end }, uploadMinimumMinutes: minimumUploadMinutes,
                    pauses: pauses, stravaTitle: stravaTitle)
    }
}

enum SyncStatus: String, Codable {
    case pending, processing, synced, failed
}

enum FitnessExport: String, Codable {
    case pending, workoutSaved, saved, alreadyRecorded

    var needsExport: Bool { self == .pending || self == .workoutSaved }
}

struct Walk: Codable, Identifiable {
    struct HistoryID: Hashable {
        let walk: UUID
        let dog: UUID?
        let author: UUID?
    }

    var historyID: HistoryID {
        HistoryID(walk: id, dog: sharingAssignment?.dog, author: sharingAssignment?.author)
    }

    static let defaultMinimumUploadMinutes = 10

    let id: UUID
    let kind: ActivityKind
    let started: Date
    let ended: Date
    let points: [RoutePoint]
    let uploadMinimumMinutes: Int?
    var pauses: [RecordingPause]?
    var stravaTitle: String?
    var syncStatus: SyncStatus = .pending
    var uploadID: String?
    var stravaID: Int64?
    var stravaMutePending: Bool?
    var athleteID: Int64?
    var syncMessage: String?
    var retryOnConnection: Bool = false
    var sharingAssignment: WalkSharingAssignment?
    var fitnessExport: FitnessExport?
    var dogProfileID: UUID?
    var stravaRequestedManually: Bool?
    var editedElapsed: TimeInterval?
    var editedDistance: Double?

    static let editableElapsed = 1.0...3_599_999.0
    static let editableDistance = 0.0...42_949_000.0

    var intervals: [DateInterval] { recordingIntervals(from: started, until: ended, pauses: pauses ?? []) }
    var recordedElapsed: TimeInterval { intervals.reduce(0) { $0 + $1.duration } }
    var elapsed: TimeInterval { editedElapsed ?? recordedElapsed }
    var routeSegments: [[RoutePoint]] { splitRoute(points, pauses: pauses ?? []) }
    var recordedDistance: Double { points.last?.distance ?? 0 }
    var distance: Double { editedDistance ?? recordedDistance }
    var hasEditedMetrics: Bool { editedElapsed != nil || editedDistance != nil }

    var exportEnd: Date {
        guard let editedElapsed else { return ended }
        let active = recordedElapsed
        let wallTime = ended.timeIntervalSince(started)
        return started.addingTimeInterval(active > 0 ? editedElapsed / active * wallTime : editedElapsed)
    }

    private func exportDate(_ date: Date, until end: Date) -> Date {
        let wallTime = ended.timeIntervalSince(started)
        guard end != ended, wallTime > 0 else { return date }
        let fraction = date.timeIntervalSince(started) / wallTime
        return started.addingTimeInterval(fraction * end.timeIntervalSince(started))
    }

    var exportPauses: [RecordingPause] {
        let end = exportEnd
        let pauses = pauses ?? []
        guard editedElapsed != nil else { return pauses }
        guard recordedElapsed > 0 else { return [] }
        return pauses.map {
            RecordingPause(started: exportDate($0.started, until: end),
                           ended: $0.ended.map { exportDate($0, until: end) })
        }
    }

    var exportIntervals: [DateInterval] {
        recordingIntervals(from: started, until: exportEnd, pauses: exportPauses)
    }

    func exportPoints(until end: Date) -> [RoutePoint] {
        guard end != ended || editedDistance != nil else { return points }
        let measured = recordedDistance
        return points.map { point in
            RoutePoint(date: exportDate(point.date, until: end), coordinate: point.coordinate,
                       altitude: point.altitude, accuracy: point.accuracy,
                       distance: measured > 0 ? point.distance / measured * distance : 0)
        }
    }

    func exportHeart(_ sample: HeartSample) -> HeartSample {
        HeartSample(date: exportDate(sample.date, until: exportEnd), bpm: sample.bpm)
    }
    var minimumUploadMinutes: Int { uploadMinimumMinutes ?? Self.defaultMinimumUploadMinutes }
    var meetsUploadMinimum: Bool { elapsed >= Double(minimumUploadMinutes) * 60 }
    var canSync: Bool {
        syncStatus != .synced && (meetsUploadMinimum || uploadID != nil || stravaRequestedManually == true
                                  || (stravaID != nil && stravaMutePending == true))
    }
    var isLocalOnly: Bool { syncStatus != .synced && !canSync }
    var externalID: String { "shibawalk-\(id.uuidString.lowercased()).fit" }
}
