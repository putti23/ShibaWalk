import Combine
import CoreLocation
import CoreMotion
import Foundation
import Network
import UIKit

@MainActor
final class WalkModel: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    static let shared = WalkModel()

    @Published private(set) var settings: DetectionSettings
    @Published private(set) var current: Recording?
    @Published private(set) var walks: [Walk] = []
    @Published private(set) var lastLocation: CLLocation?
    @Published private(set) var locationStatus: CLAuthorizationStatus = .notDetermined
    @Published private(set) var motionStatus: CMAuthorizationStatus = .notDetermined
    @Published private(set) var preciseLocation = true
    @Published private(set) var stravaConnected = false
    @Published private(set) var changingStrava = false
    @Published private(set) var syncing: Set<UUID> = []
    @Published var notice: String?

    private let location = CLLocationManager()
    private let pedometer = CMPedometer()
    private let connection = NWPathMonitor()
    private let journal = Journal()
    private let strava = Strava()
    private let heartRate = HeartRate()
    private static let preferencesKey = "shibawalk.detection"
    private let homeRegionID = "shibawalk.home"
    private var started = false
    private var hasMotionUpdates = false
    private var pendingManualStart: ActivityKind?
    private var trackingMode: TrackingMode?
    private var stepTimer: Timer?
    private var evaluating = false
    private var nextEvaluation = Date.distantPast
    private var autoStartAfter = Date()
    private var lastDraftSave = Date.distantPast
    private var syncTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    private enum TrackingMode {
        case off, detection, recording
    }

    override init() {
        let savedSettings = UserDefaults.standard.data(forKey: Self.preferencesKey)
        settings = savedSettings.flatMap { try? JSONDecoder().decode(DetectionSettings.self, from: $0) }
            ?? DetectionSettings()
        super.init()
        do {
            walks = try journal.recent()
            if let draft = try journal.draft() {
                if walks.contains(where: { $0.id == draft.id }) {
                    try journal.removeDraft()
                } else {
                    current = draft
                }
            }
        } catch {
            notice = "Nie udało się odczytać dziennika aktywności."
        }
        stravaConnected = strava.connected
    }

    var hasPedometer: Bool { CMPedometer.isStepCountingAvailable() }
    var hasHeartRate: Bool { heartRate.isAvailable }
    var isLocationAllowed: Bool { locationStatus == .authorizedAlways || locationStatus == .authorizedWhenInUse }
    var canDetect: Bool {
        hasPedometer && motionStatus == .authorized && isLocationAllowed && preciseLocation
    }

    var detectionStatus: (title: String, description: String, icon: String) {
        if !settings.autoStart {
            return ("Autostart wyłączony", "Możesz rozpocząć spacer ręcznie.", "figure.walk")
        }
        if !hasPedometer {
            return ("Krokomierz niedostępny", "Autostart wymaga iPhone’a z krokomierzem.", "exclamationmark.circle")
        }
        if !canDetect || locationStatus != .authorizedAlways {
            return ("Autostart wymaga dostępu", "Włącz Ruch i sprawność oraz dokładną lokalizację „Zawsze”.", "exclamationmark.circle")
        }
        return ("Autostart włączony",
                "\(settings.startSteps) kroków / \(settings.startMinutes) min", "location.fill")
    }

    func boot() {
        guard !started else { return }
        started = true
        location.activityType = .fitness
        location.delegate = self
        refreshPermissions()
        applyTracking()
        connection.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.syncAvailable() }
        }
        connection.start(queue: DispatchQueue(label: "ShibaWalk.connectivity"))
    }

    func becameActive() {
        boot()
        strava.reloadCredentials()
        stravaConnected = strava.connected
        refreshPermissions()
        applyTracking()
        evaluateSteps()
        syncAvailable()
    }

    func becameInactive() {
        if let current { saveDraft(current) }
    }

    func requestLocation(always: Bool) {
        switch locationStatus {
        case .notDetermined:
            if always { location.requestAlwaysAuthorization() }
            else { location.requestWhenInUseAuthorization() }
        case .authorizedWhenInUse where always:
            location.requestAlwaysAuthorization()
        case .denied, .restricted:
            openSystemSettings()
        default:
            if !preciseLocation {
                openSystemSettings()
            } else if let fix = location.location, abs(fix.timestamp.timeIntervalSinceNow) < 60 {
                lastLocation = fix
            }
        }
    }

    func requestMotion() {
        guard hasPedometer else { return }
        if motionStatus == .denied || motionStatus == .restricted {
            openSystemSettings()
            return
        }
        // A pedometer query triggers the system permission prompt, then reports its result.
        let now = Date()
        pedometer.queryPedometerData(from: now.addingTimeInterval(-60), to: now) { [weak self] _, _ in
            Task { @MainActor in
                self?.refreshPermissions()
                self?.applyTracking()
            }
        }
    }

    func updateSettings(_ update: (inout DetectionSettings) -> Void) {
        let old = settings
        var next = old
        update(&next)
        guard next != old else { return }
        do {
            UserDefaults.standard.set(try JSONEncoder().encode(next), forKey: Self.preferencesKey)
        } catch {
            notice = "Nie udało się zapisać ustawień."
            return
        }
        settings = next
        if next.autoStart != old.autoStart {
            autoStartAfter = Date().addingTimeInterval(next.autoStart ? next.startWindow : 0)
        }
        if next.home != old.home || next.homeRadius != old.homeRadius || next.finishAtHome != old.finishAtHome {
            if var draft = current {
                draft.outsideHome = false
                current = draft
                saveDraft(draft)
            }
        }
        applyTracking()
    }

    func requestHeartRate() async {
        guard hasHeartRate else { return }
        do {
            try await heartRate.authorize()
            updateSettings { $0.includeHeartRate = true }
        } catch {
            notice = "Nie udało się uzyskać dostępu do tętna."
        }
    }

    func start(_ kind: ActivityKind, automatic: Bool = false) {
        guard current == nil else { return }
        guard isLocationAllowed, preciseLocation else {
            if locationStatus == .notDetermined && !automatic {
                pendingManualStart = kind
                requestLocation(always: false)
            } else {
                notice = "Włącz dokładną lokalizację w ustawieniach iPhone’a, aby nagrać trasę."
            }
            return
        }
        let draft = Recording(kind: kind, automatic: automatic)
        do {
            try journal.save(draft)
        } catch {
            notice = "Nie udało się zapisać rozpoczętego spaceru."
            return
        }
        current = draft
        lastDraftSave = .distantPast
        nextEvaluation = .distantPast
        applyTracking()
    }

    func finish(at date: Date = Date()) {
        guard let draft = current else { return }
        let walk = draft.finish(at: date)
        do {
            try journal.save(walk)
        } catch {
            notice = "Nie udało się zapisać spaceru. Spróbuj zakończyć jeszcze raz."
            return
        }
        walks.insert(walk, at: 0)
        do {
            try journal.removeDraft()
        } catch {
            notice = "Spacer zapisano. Nie udało się usunąć zapisu roboczego."
        }
        endRecording()
        if walk.canSync { syncAvailable() }
    }

    func discardRecording(_ id: UUID) {
        guard current?.id == id else { return }
        do {
            try journal.removeDraft()
        } catch {
            notice = "Nie udało się odrzucić nagrania. Spróbuj ponownie."
            return
        }
        endRecording()
    }

    func deleteWalk(_ id: UUID) -> String? {
        guard !syncing.contains(id) else { return "Poczekaj na zakończenie synchronizacji i spróbuj ponownie." }
        guard walks.contains(where: { $0.id == id }) else { return nil }
        do {
            try journal.removeWalk(id)
        } catch {
            return "Nie udało się usunąć aktywności z dziennika."
        }
        walks.removeAll { $0.id == id }
        return nil
    }

    private func endRecording() {
        current = nil
        autoStartAfter = Date().addingTimeInterval(settings.startWindow)
        applyTracking()
    }

    func connectStrava(clientID: String, clientSecret: String) async -> String? {
        guard !changingStrava && syncing.isEmpty else { return nil }
        changingStrava = true
        defer { changingStrava = false }
        do {
            try await strava.connect(clientID: clientID, clientSecret: clientSecret)
            stravaConnected = true
        } catch {
            return error.localizedDescription
        }
        Task { syncAvailable(includingFailed: true) }
        return nil
    }

    func disconnectStrava() {
        guard !changingStrava && syncing.isEmpty else { return }
        do {
            try strava.disconnect()
            stravaConnected = false
        } catch {
            notice = error.localizedDescription
        }
    }

    func retry(_ id: UUID) {
        syncAvailable(only: id)
    }

    func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        refreshPermissions()
        applyTracking()
        if let kind = pendingManualStart, locationStatus != .notDetermined {
            pendingManualStart = nil
            start(kind)
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let fix = locations.last, fix.horizontalAccuracy >= 0,
           abs(fix.timestamp.timeIntervalSinceNow) < 60 {
            lastLocation = fix
        }
        if var draft = current {
            let count = draft.points.count
            let wasOutside = draft.outsideHome
            for fix in locations where fix.timestamp >= draft.started && fix.timestamp <= Date() {
                let point = RoutePoint(
                    date: fix.timestamp,
                    coordinate: Coordinate(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude),
                    altitude: fix.verticalAccuracy >= 0 ? fix.altitude : nil,
                    accuracy: fix.horizontalAccuracy
                )
                draft.add(point)
                let isFresh = abs(fix.timestamp.timeIntervalSinceNow) < 25
                if isFresh && draft.observeHome(point, settings: settings) {
                    current = draft
                    finish(at: fix.timestamp)
                    return
                }
            }
            if draft.points.count != count || wasOutside != draft.outsideHome {
                current = draft
                if wasOutside != draft.outsideHome || Date().timeIntervalSince(lastDraftSave) >= 12 {
                    saveDraft(draft)
                }
            }
        }
        evaluateSteps()
    }

    func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        guard region.identifier == homeRegionID else { return }
        // Region alerts wake the app. A fresh GPS fix confirms the configured boundary.
        trackingMode = nil
        applyTracking()
        evaluateSteps()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Temporary GPS failures are common and the manager will deliver fixes when it recovers.
        refreshPermissions()
    }

    private func refreshPermissions() {
        locationStatus = location.authorizationStatus
        preciseLocation = location.accuracyAuthorization == .fullAccuracy
        motionStatus = CMPedometer.authorizationStatus()
    }

    private func applyTracking() {
        guard started else { return }
        let canRecord = current != nil && isLocationAllowed && preciseLocation
        let detects = settings.autoStart && canDetect
            && (locationStatus == .authorizedAlways || UIApplication.shared.applicationState != .background)
        let mode: TrackingMode = canRecord ? .recording : (detects ? .detection : .off)

        if trackingMode != mode {
            let previousMode = trackingMode
            trackingMode = mode
            if mode != .off {
                location.desiredAccuracy = mode == .recording ? kCLLocationAccuracyBest : kCLLocationAccuracyHundredMeters
                location.distanceFilter = mode == .recording ? kCLDistanceFilterNone : 15
                location.pausesLocationUpdatesAutomatically = false
                location.allowsBackgroundLocationUpdates = mode == .recording || locationStatus == .authorizedAlways
                location.showsBackgroundLocationIndicator = mode == .recording || location.allowsBackgroundLocationUpdates
                if previousMode == .detection || previousMode == .recording { location.stopUpdatingLocation() }
                location.startUpdatingLocation()
            } else {
                location.stopUpdatingLocation()
                location.allowsBackgroundLocationUpdates = false
            }
        } else if mode == .detection {
            location.allowsBackgroundLocationUpdates = locationStatus == .authorizedAlways
            location.showsBackgroundLocationIndicator = location.allowsBackgroundLocationUpdates
        }

        if (detects || current != nil) && locationStatus == .authorizedAlways
            && CLLocationManager.significantLocationChangeMonitoringAvailable() {
            location.startMonitoringSignificantLocationChanges()
        } else {
            location.stopMonitoringSignificantLocationChanges()
        }

        updateHomeRegion()
        let needsSteps = (detects || (current != nil && settings.autoFinish))
            && hasPedometer && motionStatus == .authorized
        if needsSteps && !hasMotionUpdates {
            hasMotionUpdates = true
            pedometer.startUpdates(from: Date()) { [weak self] _, _ in
                Task { @MainActor in self?.evaluateSteps() }
            }
            stepTimer = Timer.scheduledTimer(withTimeInterval: 12, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.evaluateSteps() }
            }
        } else if !needsSteps && hasMotionUpdates {
            hasMotionUpdates = false
            pedometer.stopUpdates()
            stepTimer?.invalidate()
            stepTimer = nil
        }
    }

    private func updateHomeRegion() {
        let monitored = location.monitoredRegions.first(where: { $0.identifier == homeRegionID }) as? CLCircularRegion
        guard current != nil, let home = settings.home, settings.finishAtHome,
              locationStatus == .authorizedAlways,
              CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else {
            if let monitored { location.stopMonitoring(for: monitored) }
            return
        }
        let radius = min(Double(settings.homeRadius), location.maximumRegionMonitoringDistance)
        guard radius > 0 else { return }
        if let monitored {
            if monitored.center.latitude == home.latitude && monitored.center.longitude == home.longitude
                && monitored.radius == radius { return }
            location.stopMonitoring(for: monitored)
        }
        let region = CLCircularRegion(
            center: CLLocationCoordinate2D(latitude: home.latitude, longitude: home.longitude),
            radius: radius, identifier: homeRegionID
        )
        region.notifyOnExit = false
        location.startMonitoring(for: region)
    }

    private func evaluateSteps() {
        let now = Date()
        guard hasMotionUpdates, !evaluating, now >= nextEvaluation else { return }
        let isFinishing = current != nil
        let configuration = settings
        guard isFinishing ? configuration.autoFinish : configuration.autoStart && now >= autoStartAfter else { return }
        let window = isFinishing ? configuration.stopWindow : configuration.startWindow
        let from = now.addingTimeInterval(-window)
        let draft = current
        guard draft.map({ $0.started <= from }) ?? true else { return }
        evaluating = true
        nextEvaluation = now.addingTimeInterval(8)
        Task {
            defer { evaluating = false }
            guard let count = await steps(from: from, to: now),
                  settings == configuration, current?.id == draft?.id else { return }
            if let draft {
                guard configuration.shouldFinish(steps: count) else { return }
                let cutoff = await StepCutoff.locate(
                    startedAt: draft.started, windowStart: from, now: now, recentCount: count
                ) { from, to in await self.steps(from: from, to: to) }
                guard let end = cutoff,
                      current?.id == draft.id, settings == configuration else { return }
                finish(at: end)
            } else if configuration.shouldStart(steps: count) {
                start(configuration.defaultKind, automatic: true)
            }
        }
    }

    private func steps(from: Date, to: Date) async -> Int? {
        guard from < to else { return 0 }
        return await withCheckedContinuation { continuation in
            pedometer.queryPedometerData(from: from, to: to) { data, _ in
                continuation.resume(returning: data?.numberOfSteps.intValue)
            }
        }
    }

    private func saveDraft(_ draft: Recording) {
        do {
            try journal.save(draft)
            lastDraftSave = Date()
        } catch {
            notice = "Nie udało się zapisać postępu trasy."
        }
    }

    private func save(_ walk: Walk) throws {
        try journal.save(walk)
        if let index = walks.firstIndex(where: { $0.id == walk.id }) { walks[index] = walk }
    }

    private func syncAvailable(only: UUID? = nil, includingFailed: Bool = false) {
        guard stravaConnected else { return }
        guard syncTask == nil, !changingStrava else { return }
        let queue = walks.filter { walk in
            guard walk.canSync else { return false }
            if let only { return walk.id == only }
            return walk.syncStatus != .failed || walk.retryOnConnection || includingFailed
        }
        guard !queue.isEmpty else { return }

        syncing = Set(queue.map(\.id))
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "ShibaWalk.Strava") { [weak self] in
            Task { @MainActor in
                self?.syncTask?.cancel()
                self?.endBackgroundTask()
            }
        }
        syncTask = Task {
            defer {
                syncing.removeAll()
                syncTask = nil
                endBackgroundTask()
                schedulePolling()
            }
            for walk in queue where !Task.isCancelled {
                await sync(walk)
                syncing.remove(walk.id)
            }
            // Include a walk that finished while this batch was running.
            if let newWalk = walks.first(where: { record in
                record.canSync && record.syncStatus == .pending && !queue.contains(where: { $0.id == record.id })
            }), !Task.isCancelled {
                let id = newWalk.id
                Task { syncAvailable(only: id) }
            }
        }
    }

    private func sync(_ original: Walk) async {
        guard original.canSync else { return }
        var walk = original
        do {
            guard let athlete = strava.athleteID else { throw Strava.Failure.disconnected }
            guard walk.athleteID == nil || walk.athleteID == athlete else { throw Strava.Failure.wrongAthlete }
            walk.athleteID = athlete
            walk.syncMessage = nil
            try save(walk)

            if walk.uploadID == nil {
                let heart = settings.includeHeartRate ? await heartRate.samples(for: walk) : []
                try Task.checkCancellation()
                let result = try await strava.createUpload(walk: walk, file: FIT.encode(walk, heart: heart))
                if try apply(result, to: &walk) { return }
            }
            for delay in [2, 4, 8] {
                guard let id = walk.uploadID else { throw Strava.Failure.invalidResponse }
                try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
                let result = try await strava.checkUpload(id)
                if try apply(result, to: &walk) { return }
            }
        } catch {
            guard !Task.isCancelled else { return }
            walk.syncStatus = .failed
            walk.syncMessage = error.localizedDescription
            walk.retryOnConnection = (error as? Strava.Failure)?.retryable ?? (error as? URLError != nil)
            do { try save(walk) }
            catch { notice = "Nie udało się zapisać statusu wysyłki do Strava." }
        }
    }

    private func apply(_ upload: Strava.Upload, to walk: inout Walk) throws -> Bool {
        if let activity = upload.activityID, activity > 0 {
            walk.stravaID = activity
            walk.syncStatus = .synced
        } else if let message = upload.error, !message.isEmpty {
            // Strava can report a duplicate after a request succeeded but its response was lost.
            if message.localizedCaseInsensitiveContains("duplicate"),
               let match = message.range(of: #"(?i)activity\s+\d+"#, options: .regularExpression),
               let id = Int64(message[match].split(whereSeparator: \.isWhitespace).last ?? "") {
                walk.stravaID = id
                walk.syncStatus = .synced
            } else {
                walk.uploadID = nil
                throw Strava.Failure.processing(message)
            }
        } else if let job = upload.jobID ?? walk.uploadID {
            walk.uploadID = job
            walk.syncStatus = .processing
        } else {
            throw Strava.Failure.invalidResponse
        }
        walk.retryOnConnection = false
        try save(walk)
        return walk.syncStatus == .synced
    }

    private func schedulePolling() {
        pollTask?.cancel()
        guard UIApplication.shared.applicationState == .active,
              walks.contains(where: { $0.canSync && $0.syncStatus == .processing }) else { return }
        pollTask = Task {
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            guard !Task.isCancelled, UIApplication.shared.applicationState == .active,
                  let walk = walks.first(where: { $0.canSync && $0.syncStatus == .processing }) else { return }
            syncAvailable(only: walk.id)
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
