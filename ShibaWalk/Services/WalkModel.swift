import Combine
import CoreLocation
import CoreMotion
import Foundation
import Network
import OSLog
import UIKit

@MainActor
final class WalkModel: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    static let shared = WalkModel()
    static let minimumUploadRange = 0...1_440

    @Published private(set) var settings: DetectionSettings
    @Published private(set) var minimumUploadMinutes: Int
    @Published private(set) var stravaMuteFollowers: Bool
    @Published private(set) var holdsLegacyPrivateUploads: Bool
    @Published private(set) var current: Recording?
    @Published private(set) var recordingSteps: Int?
    @Published private(set) var events: [ActivityLogEntry] = []
    @Published private var localWalks: [Walk] = []
    let sharing: WalkSharing
    private var sharingObservation: AnyCancellable?

    var walks: [Walk] {
        let local = localWalks.filter { !sharing.pendingDelete($0.id) }
        let localIDs = Set(local.map(\.historyID))
        return (local + sharing.peers.filter { !localIDs.contains($0.historyID) }).sorted {
            if $0.started == $1.started { return $0.id.uuidString > $1.id.uuidString }
            return $0.started > $1.started
        }
    }
    @Published private(set) var lastLocation: CLLocation?
    @Published private(set) var locationStatus: CLAuthorizationStatus = .notDetermined
    @Published private(set) var motionStatus: CMAuthorizationStatus = .notDetermined
    @Published private(set) var preciseLocation = true
    @Published private(set) var stravaConnected = false
    @Published private(set) var stravaCanMute = false
    @Published private(set) var changingStrava = false
    @Published private(set) var syncing: Set<UUID> = []
    @Published var notice: String?
    @Published private(set) var fitnessEnabled: Bool
    @Published private(set) var changingFitness = false
    @Published private(set) var fitnessError = false
    @Published private(set) var fitnessSyncing: Set<UUID> = []

    private let location = CLLocationManager()
    // A separate delegate source keeps coarse wake events out of the GPS track.
    private let movementMonitor = CLLocationManager()
    private var monitoringMovement: Bool?
    private var wakeCheck: AutoStartCheck?
    private var wakeRetry: Task<Void, Never>?
    private var wakeBudget: UIBackgroundTaskIdentifier = .invalid
    private var evaluateAfterCurrentQuery = false
    private var logNextStepCount = false
    private let pedometer = CMPedometer()
    private let connection = NWPathMonitor()
    private let wifi = NWPathMonitor(requiredInterfaceType: .wifi)
    private var wifiConnected: Bool?
    private var lastStartBlock: String?
    private let journal: Journal
    private let strava = Strava()
    private let appleFitness = AppleFitness()
    private let liveActivity = WalkLiveActivity()
    private static let preferencesKey = "shibawalk.detection"
    private static let autoStartFromKey = "shibawalk.autoStartFrom"
    private static let fitnessKey = "shibawalk.appleFitness"
    private static let minimumUploadKey = "shibawalk.minimumUploadMinutes"
    private static let legacyStravaPrivacyKey = "shibawalk.stravaOnlyMe"
    private static let stravaMuteFollowersKey = "shibawalk.stravaMuteFollowers"
    private static let firstGPSWarningMessage = "Brak punktu GPS o wystarczającej dokładności po 45 sekundach automatycznego nagrywania."
    private static let routeLog = Logger(subsystem: "pl.shibawalk.personal", category: "route")
    private let homeRegionID = "shibawalk.home"
    private var started = false
    private var hasMotionUpdates = false
    private var pendingManualStart: (kind: ActivityKind, reference: RouteReference?)?
    var awaitsLocationForFollowing: Bool { pendingManualStart?.reference != nil }
    private var recordsLocation = false
    private var alwaysAuthorizationSession: AnyObject?
    private var liveLocationTask: Task<Void, Never>?
    private var firstGPSWarning: Task<Void, Never>?
    private var homeRegion: CLCircularRegion?
    private var isAtHome = false
    private var homeCheckStartedAt: Date?
    private var nextHomeCheck = Date.distantPast
    private var stepTimer: Timer?
    private var evaluating = false
    private var nextEvaluation = Date.distantPast
    private var autoStartFrom: Date
    private var lastDraftSave = Date.distantPast
    private var syncTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var fitnessTask: Task<Void, Never>?
    private var fitnessBackgroundTask = UIBackgroundTaskIdentifier.invalid
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    override init() {
        let journal = Journal()
        self.journal = journal
        sharing = WalkSharing(journal: journal)
        let savedSettings = UserDefaults.standard.data(forKey: Self.preferencesKey)
        settings = savedSettings.flatMap { try? JSONDecoder().decode(DetectionSettings.self, from: $0) }
            ?? DetectionSettings()
        autoStartFrom = UserDefaults.standard.object(forKey: Self.autoStartFromKey) as? Date ?? .distantPast
        fitnessEnabled = UserDefaults.standard.bool(forKey: Self.fitnessKey)
        stravaMuteFollowers = UserDefaults.standard.bool(forKey: Self.stravaMuteFollowersKey)
        holdsLegacyPrivateUploads = UserDefaults.standard.bool(forKey: Self.legacyStravaPrivacyKey)
        minimumUploadMinutes = UserDefaults.standard.object(forKey: Self.minimumUploadKey) as? Int
            ?? Walk.defaultMinimumUploadMinutes
        super.init()
        do {
            localWalks = sharing.accountResetPending ? [] : try journal.recent()
            if !sharing.accountResetPending, let draft = try journal.draft() {
                if walks.contains(where: { $0.id == draft.id }) {
                    try journal.removeDraft()
                } else {
                    current = draft
                }
            }
        } catch {
            notice = AppLanguage.text("Nie udało się odczytać dziennika aktywności.")
        }
        events = sharing.accountResetPending ? [] : (try? journal.events()) ?? []
        stravaConnected = strava.connected
        stravaCanMute = strava.canMute
        sharingObservation = sharing.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        sharing.localJournal = { [weak self] in self?.localWalks ?? [] }
        sharing.onAutoDogChange = { [weak self] in
            self?.resetAutoStart()
            self?.applyTracking()
        }
        sharing.onLocalRemoval = { [weak self] id in
            try self?.journal.removeWalk(id)
            self?.localWalks.removeAll { $0.id == id }
        }
        sharing.onHistoricalAssignment = { [weak self] id, assignment in
            guard let self, let index = localWalks.firstIndex(where: { $0.id == id }),
                  localWalks[index].sharingAssignment == nil, !sharing.pendingDelete(id) else { return nil }
            var walk = localWalks[index]
            walk.sharingAssignment = assignment
            try journal.save(walk)
            localWalks[index] = walk
            return walk
        }
        sharing.onActivityErasure = { [weak self] account, cutoff in
            guard let self else { return }
            for walk in localWalks where (walk.sharingAssignment?.author ?? account) == account && walk.ended <= cutoff {
                try journal.removeWalk(walk.id)
                localWalks.removeAll { $0.id == walk.id }
            }
        }
        sharing.onAccountRemoval = { [weak self] in
            guard let self else { return }
            try await clearLocalAccount()
        }
        sharing.hasLegacySettings = { [weak self] in
            guard let self else { return true }
            strava.reloadCredentials()
            return strava.connected || Self.accountPreferences.contains { UserDefaults.standard.object(forKey: $0) != nil }
        }
    }

    private static let accountPreferences = [preferencesKey, fitnessKey, minimumUploadKey, legacyStravaPrivacyKey, stravaMuteFollowersKey, "discoveryBlockedAuthors"]

    private func clearLocalAccount() async throws {
        let upload = syncTask
        let poll = pollTask
        let fitness = fitnessTask
        upload?.cancel()
        poll?.cancel()
        fitness?.cancel()
        await upload?.value
        await poll?.value
        await fitness?.value
        guard !changingStrava else { throw SharingError.unavailable }
        try strava.disconnect()
        stravaConnected = false
        stravaCanMute = false
        try journal.clearLocalAccountData()
        localWalks = []
        events = []
        notice = nil
        lastLocation = nil
        settings = DetectionSettings()
        minimumUploadMinutes = Walk.defaultMinimumUploadMinutes
        stravaMuteFollowers = false
        holdsLegacyPrivateUploads = false
        fitnessEnabled = false
        fitnessError = false
        for key in Self.accountPreferences {
            UserDefaults.standard.removeObject(forKey: key)
        }
        endRecording()
    }

    var hasPedometer: Bool { CMPedometer.isStepCountingAvailable() }
    var canAddReviewWalk: Bool { sharing.isReviewAccount && sharing.launchAuthorized && localWalks.isEmpty }

    func addReviewWalk() {
        guard canAddReviewWalk else { return }
        let ended = Date()
        let coordinates = [
            Coordinate(latitude: 50.0550, longitude: 19.9216),
            Coordinate(latitude: 50.0563, longitude: 19.9180),
            Coordinate(latitude: 50.0578, longitude: 19.9164),
            Coordinate(latitude: 50.0592, longitude: 19.9132),
            Coordinate(latitude: 50.0607, longitude: 19.9125)
        ]
        let started = ended.addingTimeInterval(-8 * 60)
        var points: [RoutePoint] = []
        for (index, point) in coordinates.enumerated() {
            let distance = points.last.map { $0.distance + point.distance(to: $0.coordinate) } ?? 0
            points.append(RoutePoint(date: started.addingTimeInterval(Double(index) * 120),
                                     coordinate: point, altitude: nil, accuracy: 5, distance: distance))
        }
        let walk = Walk(id: UUID(), kind: .walk, started: started, ended: ended, points: points,
                        uploadMinimumMinutes: Walk.defaultMinimumUploadMinutes, sharingAssignment: sharing.assignment())
        do {
            try journal.save(walk)
            localWalks.insert(walk, at: 0)
            sharing.kick()
        } catch {
            notice = AppLanguage.text("Nie udało się dodać przykładowego spaceru.")
        }
    }

    var hasAppleFitness: Bool { appleFitness.isAvailable }
    var isLocationAllowed: Bool { locationStatus == .authorizedAlways || locationStatus == .authorizedWhenInUse }
    var canDetect: Bool {
        hasPedometer && motionStatus == .authorized && isLocationAllowed && preciseLocation
    }

    private var detectsSteps: Bool {
        sharing.appTermsAccepted && sharing.hasAutoStartDog && settings.autoStart && canDetect
            && (locationStatus == .authorizedAlways || UIApplication.shared.applicationState != .background)
    }

    var backgroundRefreshLimited: Bool { UIApplication.shared.backgroundRefreshStatus != .available }

    var detectionStatus: (title: String, description: String, icon: String) {
        if !settings.autoStart || !sharing.hasAutoStartDog {
            return (AppLanguage.text("Autostart wyłączony"), AppLanguage.text("Możesz rozpocząć spacer ręcznie."), "figure.walk")
        }
        if !hasPedometer {
            return (AppLanguage.text("Krokomierz niedostępny"), AppLanguage.text("Autostart wymaga iPhone’a z krokomierzem."), "exclamationmark.circle")
        }
        if !canDetect || locationStatus != .authorizedAlways {
            return (AppLanguage.text("Autostart wymaga dostępu"), AppLanguage.text("Włącz Ruch i sprawność oraz dokładną lokalizację „Zawsze”."), "exclamationmark.circle")
        }
        if backgroundRefreshLimited {
            return (AppLanguage.text("Autostart ograniczony"), AppLanguage.text("Sprawdź odświeżanie w tle i tryb niskiego zużycia energii."), "exclamationmark.circle")
        }
        return (AppLanguage.text("Autostart włączony"),
                AppLanguage.text("%lld kroków / %lld min", Int(settings.startSteps), Int(settings.startMinutes)), "location.fill")
    }

    func boot(locationLaunch: Bool = false) {
        guard !started else { return }
        started = true
        location.activityType = .fitness
        location.delegate = self
        movementMonitor.delegate = self
        refreshPermissions()
        applyTracking()
        connection.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                self?.syncAvailable()
                self?.sharing.kick()
            }
        }
        connection.start(queue: DispatchQueue(label: "ShibaWalk.connectivity"))
        wifi.pathUpdateHandler = { [weak self] path in
            let connected = path.status == .satisfied
            Task { @MainActor in self?.wifiChanged(connected) }
        }
        wifi.start(queue: DispatchQueue(label: "ShibaWalk.wifi"))
        if locationLaunch { checkAfterWake(.launch) }
    }

    func becameActive() {
        boot()
        strava.reloadCredentials()
        stravaConnected = strava.connected
        stravaCanMute = strava.canMute
        refreshPermissions()
        applyTracking()
        if let homeRegion { location.requestState(for: homeRegion) }
        updateLiveActivity()
        if current == nil, settings.autoStart {
            if !canDetect || locationStatus != .authorizedAlways {
                logOnce("Autostart w tle wymaga ruchu i dokładnej lokalizacji „Zawsze”.")
            } else if backgroundRefreshLimited {
                logOnce("Autostart. Odświeżanie w tle jest niedostępne.")
            }
            if detectsSteps { logNextStepCount = true }
        }
        evaluateSteps()
        syncAvailable()
        exportFitnessQueue()
        sharing.becameActive()
    }

    func becameInactive() {
        if let current { saveDraft(current) }
        sharing.becameInactive()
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
            notice = AppLanguage.text("Nie udało się zapisać ustawień.")
            return
        }
        settings = next
        endWakeCheck()
        cancelHomeCheck()
        if next.autoStart != old.autoStart || next.home != old.home || next.homeRadius != old.homeRadius
            || next.startZones != old.startZones {
            resetAutoStart()
        }
        if next.home != old.home || next.homeRadius != old.homeRadius || next.finishAtHome != old.finishAtHome
            || next.finishZones != old.finishZones || next.automaticEnd != old.automaticEnd {
            if var draft = current {
                draft.outsideHome = false
                draft.outsideFinishZones = nil
                if !next.automaticEnd { draft.pendingWiFiFinish = nil }
                current = draft
                saveDraft(draft)
            }
        }
        applyTracking()
        if next.automaticStrava && !old.automaticStrava { syncAvailable(includingFailed: true) }
    }

    func setMinimumUploadMinutes(_ minutes: Int) {
        guard Self.minimumUploadRange.contains(minutes), minutes != minimumUploadMinutes else { return }
        UserDefaults.standard.set(minutes, forKey: Self.minimumUploadKey)
        minimumUploadMinutes = minutes
    }

    func setStravaMuteFollowers(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.stravaMuteFollowersKey)
        stravaMuteFollowers = enabled
        if enabled { resumeLegacyStravaUploads() }
        else { syncAvailable() }
    }

    func resumeLegacyStravaUploads() {
        UserDefaults.standard.removeObject(forKey: Self.legacyStravaPrivacyKey)
        holdsLegacyPrivateUploads = false
        syncAvailable()
    }

    func setFitnessEnabled(_ enabled: Bool) async {
        guard hasAppleFitness, !changingFitness else { return }
        changingFitness = true
        defer { changingFitness = false }
        if enabled {
            do { try await appleFitness.authorize() }
            catch {
                notice = AppLanguage.text("Zezwól ShibaWalk na zapisywanie treningów, tras i dystansu w aplikacji Zdrowie.")
                return
            }
        }
        fitnessEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.fitnessKey)
        if enabled { exportFitnessQueue() }
        else {
            fitnessTask?.cancel()
            fitnessError = false
        }
    }

    func sendToFitness(_ id: UUID) async -> String? {
        guard hasAppleFitness, fitnessTask == nil, !changingFitness,
              localWalks.contains(where: { $0.id == id }),
              !sharing.pendingDelete(id) else { return nil }
        changingFitness = true
        defer { changingFitness = false }
        do {
            try await appleFitness.authorize()
            guard let index = localWalks.firstIndex(where: { $0.id == id }), !sharing.pendingDelete(id) else { return nil }
            if localWalks[index].fitnessExport == nil {
                var walk = localWalks[index]
                walk.fitnessExport = .pending
                try journal.save(walk)
                localWalks[index] = walk
            }
            exportFitnessQueue(only: id)
            await fitnessTask?.value
            return fitnessError ? AppLanguage.text("Nie udało się zapisać aktywności w Apple Fitness.") : nil
        } catch {
            return AppLanguage.text("Zezwól ShibaWalk na zapisywanie treningów, tras i dystansu w aplikacji Zdrowie.")
        }
    }

    func exportFitnessQueue(only: UUID? = nil) {
        guard !sharing.accountResetPending, fitnessEnabled || only != nil, hasAppleFitness, fitnessTask == nil else { return }
        let queue = localWalks.filter {
            $0.fitnessExport?.needsExport == true && !sharing.pendingDelete($0.id) && (only == nil || only == $0.id)
        }
        guard !queue.isEmpty else { return }
        fitnessSyncing = Set(queue.map(\.id))
        fitnessBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "ShibaWalk.AppleFitness") { [weak self] in
            Task { @MainActor in
                self?.fitnessTask?.cancel()
                self?.endFitnessBackgroundTask()
            }
        }
        fitnessTask = Task {
            defer {
                fitnessTask = nil
                fitnessSyncing.removeAll()
                endFitnessBackgroundTask()
            }
            var failed = false
            for walk in queue where !Task.isCancelled {
                guard localWalks.contains(where: { $0.id == walk.id }), !sharing.pendingDelete(walk.id) else { continue }
                do {
                    try await appleFitness.export(walk) { status in
                        guard let index = localWalks.firstIndex(where: { $0.id == walk.id }) else { return }
                        var current = localWalks[index]
                        current.fitnessExport = status
                        try journal.save(current)
                        localWalks[index] = current
                    }
                } catch {
                    if !Task.isCancelled { failed = true }
                }
                fitnessSyncing.remove(walk.id)
            }
            if !Task.isCancelled {
                fitnessError = failed
                if localWalks.contains(where: { walk in
                    walk.fitnessExport?.needsExport == true && !queue.contains(where: { $0.id == walk.id }) && !sharing.pendingDelete(walk.id)
                }) {
                    Task { exportFitnessQueue() }
                }
            }
        }
    }

    private func endFitnessBackgroundTask() {
        guard fitnessBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(fitnessBackgroundTask)
        fitnessBackgroundTask = .invalid
    }

    func follow(_ detail: PublicWalkDetail) {
        let segments = detail.mapSegments.map { line in
            line.filter(CLLocationCoordinate2DIsValid).map {
                Coordinate(latitude: $0.latitude, longitude: $0.longitude)
            }
        }.filter { $0.count > 1 }
        guard detail.status == .published, !segments.isEmpty else { return }
        let reference = RouteReference(title: detail.title, segments: segments)
        if current == nil { start(.walk, reference: reference) }
        else { updateReference(reference) }
    }

    func updateReference(_ reference: RouteReference?) {
        guard var draft = current else { return }
        draft.referenceRoute = reference
        do {
            try journal.save(draft)
            current = draft
            lastDraftSave = Date()
        } catch {
            notice = AppLanguage.text("Nie udało się zapisać postępu trasy.")
        }
    }

    func start(_ kind: ActivityKind, automatic: Bool = false, reference: RouteReference? = nil) {
        guard current == nil, !automatic || (sharing.hasAutoStartDog && mayStartOnCurrentNetwork()) else { return }
        guard isLocationAllowed, preciseLocation else {
            if locationStatus == .notDetermined && !automatic {
                pendingManualStart = (kind, reference)
                requestLocation(always: false)
            } else {
                notice = AppLanguage.text("Włącz dokładną lokalizację w ustawieniach iPhone’a, aby nagrać trasę.")
            }
            return
        }
        var draft = Recording(kind: kind, automatic: automatic)
        draft.dogProfileID = automatic ? sharing.autoStartDog : sharing.selectedDog
        draft.sharingAssignment = sharing.assignment(for: draft.dogProfileID)
        draft.referenceRoute = reference
        do {
            try journal.save(draft)
        } catch {
            notice = AppLanguage.text("Nie udało się zapisać rozpoczętego spaceru.")
            return
        }
        current = draft
        recordingSteps = nil
        lastStartBlock = nil
        lastDraftSave = .distantPast
        nextEvaluation = .distantPast
        log(automatic ? "Rozpoczęto automatycznie." : "Rozpoczęto ręcznie.")
        applyTracking()
        updateLiveActivity()
    }

    func finish(at date: Date = Date(), reason: String = "Zakończono ręcznie.") {
        guard let draft = current else { return }
        var walk = draft.finish(at: date, minimumUploadMinutes: minimumUploadMinutes,
                                stravaTitle: settings.stravaTitle(for: draft.kind))
        walk.dogProfileID = draft.dogProfileID
        walk.sharingAssignment = draft.sharingAssignment
        if fitnessEnabled, hasAppleFitness, walk.elapsed > 0 { walk.fitnessExport = .pending }
        do {
            try journal.save(walk)
        } catch {
            notice = AppLanguage.text("Nie udało się zapisać spaceru. Spróbuj zakończyć jeszcze raz.")
            return
        }
        localWalks.insert(walk, at: 0)
        exportFitnessQueue()
        if sharing.enabled { sharing.kick() }
        do {
            try journal.removeDraft()
        } catch {
            notice = AppLanguage.text("Spacer zapisano. Nie udało się usunąć zapisu roboczego.")
        }
        if draft.awaitsFirstGPSPoint {
            log("Spacer rozpoczęty automatycznie zakończył się bez zapisanego punktu GPS.")
        }
        log(reason)
        endRecording()
        if walk.canSync { syncAvailable() }
        else { log("Pominięto Stravę. Czas nagrania poniżej \(walk.minimumUploadMinutes) min.") }
    }

    func discardRecording(_ id: UUID) {
        guard current?.id == id else { return }
        do {
            try journal.removeDraft()
        } catch {
            notice = AppLanguage.text("Nie udało się odrzucić nagrania. Spróbuj ponownie.")
            return
        }
        log("Odrzucono nagranie.")
        endRecording()
    }

    func togglePause(_ id: UUID) {
        guard var draft = current, draft.id == id else { return }
        let resume = draft.isPaused
        if resume { draft.resume(at: Date()) }
        else { draft.pause(at: Date()) }
        do {
            try journal.save(draft)
        } catch {
            notice = AppLanguage.text("Nie udało się zmienić stanu nagrania.")
            return
        }
        current = draft
        lastDraftSave = Date()
        nextEvaluation = .distantPast
        log(resume ? "Wznowiono nagranie." : "Wstrzymano nagranie.")
        applyTracking()
        updateLiveActivity()
        evaluateSteps()
    }

    func isLocal(_ walk: Walk) -> Bool { localWalks.contains { $0.historyID == walk.historyID } }

    func isSyncingMetrics(_ id: UUID) -> Bool {
        syncing.contains(id) || fitnessSyncing.contains(id) || sharing.uploadingWalks.contains(id)
    }

    func hasSyncedMetrics(_ walk: Walk) -> Bool {
        walk.stravaID != nil || walk.uploadID != nil || walk.syncStatus == .synced
            || walk.fitnessExport.map { $0 != .pending } == true || sharing.isUploaded(walk)
    }

    func editWalk(_ id: UUID, elapsed: TimeInterval?, distance: Double?) -> String? {
        guard var walk = localWalks.first(where: { $0.id == id }),
              sharing.isOwn(walk), !sharing.pendingDelete(id), !sharing.accountResetPending else {
            return AppLanguage.text("Możesz edytować tylko własny spacer zapisany na tym iPhonie.")
        }
        guard !isSyncingMetrics(id) else {
            return AppLanguage.text("Poczekaj na zakończenie synchronizacji i spróbuj ponownie.")
        }
        guard elapsed.map(Walk.editableElapsed.contains) ?? true,
              distance.map(Walk.editableDistance.contains) ?? true else {
            return AppLanguage.text("Sprawdź wpisany czas i dystans.")
        }
        if let elapsed { walk.editedElapsed = elapsed == walk.recordedElapsed ? nil : elapsed }
        if let distance { walk.editedDistance = distance == walk.recordedDistance ? nil : distance }
        do { try save(walk) }
        catch { return AppLanguage.text("Nie udało się zapisać zmian w spacerze.") }

        if walk.syncStatus == .pending { syncAvailable() }
        exportFitnessQueue()
        sharing.kick()
        return nil
    }

    func deleteWalk(_ id: UUID) -> String? {
        guard !syncing.contains(id) else { return AppLanguage.text("Poczekaj na zakończenie synchronizacji i spróbuj ponownie.") }
        guard let walk = walks.first(where: { $0.id == id }) else { return nil }
        guard sharing.isOwn(walk) else { return AppLanguage.text("Możesz usunąć tylko własny spacer.") }
        do {
            try sharing.markForDeletion(walk)
            try journal.removeWalk(id)
        } catch {
            return AppLanguage.text("Nie udało się usunąć aktywności z dziennika.")
        }
        localWalks.removeAll { $0.id == id }
        return nil
    }

    private func endRecording() {
        current = nil
        recordingSteps = nil
        updateLiveActivity()
        resetAutoStart()
        applyTracking()
    }

    private func updateLiveActivity() {
        liveActivity.update(current, canStart: UIApplication.shared.applicationState == .active)
    }

    private func resetAutoStart() {
        endWakeCheck()
        cancelHomeCheck()
        nextEvaluation = .distantPast
        autoStartFrom = Date()
        UserDefaults.standard.set(autoStartFrom, forKey: Self.autoStartFromKey)
        nextHomeCheck = .distantPast
        lastStartBlock = nil
    }

    private func logOnce(_ message: String) {
        if events.first?.event != message { log(message) }
    }

    private func log(_ text: String) {
        events.insert(ActivityLogEntry(text), at: 0)
        if events.count > 100 { events.removeLast(events.count - 100) }
        do {
            try journal.saveEvents(events)
        } catch {
            Self.routeLog.error("Could not save the activity log.")
        }
    }

    private func updateFirstGPSWarning() {
        firstGPSWarning?.cancel()
        firstGPSWarning = nil
        guard let draft = current, let delay = draft.firstGPSWarningDelay(at: Date()) else { return }
        guard isLocationAllowed, preciseLocation else {
            logMissingFirstGPS(for: draft.id, "Brak dokładnego dostępu do lokalizacji po autostarcie.")
            return
        }
        if delay == 0 {
            logMissingFirstGPS(for: draft.id, Self.firstGPSWarningMessage)
            return
        }
        firstGPSWarning = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return }
            self?.updateFirstGPSWarning()
        }
    }

    private func logMissingFirstGPS(for id: UUID, _ message: String) {
        guard var draft = current, draft.id == id, draft.awaitsFirstGPSPoint, !draft.isPaused else { return }
        draft.loggedMissingInitialGPS = true
        current = draft
        saveDraft(draft)
        log(message)
    }

    private func logBlockedStart(_ reason: String) {
        guard lastStartBlock != reason else { return }
        lastStartBlock = reason
        log("Kroki spełniły próg. Pominięto start. " + reason)
    }

    private func mayStartOnCurrentNetwork() -> Bool {
        let status = wifiStatus
        if status == true { logBlockedStart("Połączenie z Wi-Fi.") }
        return status == false
    }

    // Fail closed until the initial path callback. A newly connected path may
    // already be visible before its callback runs on the main actor.
    private var wifiStatus: Bool? {
        wifi.currentPath.status == .satisfied ? true : wifiConnected
    }

    private func wifiChanged(_ connected: Bool) {
        guard wifiConnected != connected else { return }
        let wasConnected = wifiConnected
        wifiConnected = connected
        if let draft = current {
            if connected, settings.automaticEnd,
               draft.automatic || wasConnected == false || draft.pendingWiFiFinish == true {
                if !finishForWiFi(), draft.pendingWiFiFinish != true {
                    var next = draft
                    next.pendingWiFiFinish = true
                    current = next
                    saveDraft(next)
                }
            } else if !connected && draft.pendingWiFiFinish == true {
                var next = draft
                next.pendingWiFiFinish = nil
                current = next
                saveDraft(next)
            }
        } else if connected && homeCheckStartedAt != nil {
            logBlockedStart("Połączenie z Wi-Fi.")
            cancelHomeCheck()
        }
        if connected {
            endWakeCheck()
        } else if wasConnected == true, current == nil {
            checkAfterWake(.wifiLoss)
        } else {
            // The first result isn't a disconnection. It can unblock a cold launch.
            evaluatePromptly()
        }
    }

    @discardableResult
    private func finishForWiFi(at now: Date = Date()) -> Bool {
        guard settings.automaticEnd, wifiConnected == true, let draft = current, draft.automaticFinishFloor(at: now) != nil else { return false }
        finish(at: now, reason: "Zakończono po połączeniu z Wi-Fi.")
        return current == nil
    }

    func connectStrava(clientID: String, clientSecret: String) async -> String? {
        guard !changingStrava && syncing.isEmpty else { return nil }
        changingStrava = true
        defer { changingStrava = false }
        do {
            try await strava.connect(clientID: clientID, clientSecret: clientSecret, forMuting: stravaMuteFollowers)
            stravaConnected = true
            stravaCanMute = strava.canMute
        } catch {
            return error.localizedDescription
        }
        Task { syncAvailable(includingFailed: true) }
        return nil
    }

    func authorizeStravaMuting() async -> String? {
        guard !changingStrava, syncing.isEmpty else { return nil }
        changingStrava = true
        defer { changingStrava = false }
        do {
            try await strava.enableMuting()
            stravaCanMute = strava.canMute
        } catch { return error.localizedDescription }
        Task { syncAvailable(includingFailed: true) }
        return nil
    }

    func disconnectStrava() {
        guard !changingStrava && syncing.isEmpty else { return }
        do {
            try strava.disconnect()
            stravaConnected = false
            stravaCanMute = false
        } catch {
            notice = error.localizedDescription
        }
    }

    func stravaUploadBlock(for walk: Walk) -> String? {
        guard walk.uploadID == nil, walk.stravaID == nil else { return nil }
        if holdsLegacyPrivateUploads {
            return AppLanguage.text("Wznów wysyłkę w ustawieniach Stravy w ShibaWalk.")
        }
        if (stravaMuteFollowers || walk.stravaMutePending == true) && !stravaCanMute {
            return Strava.Failure.missingMuteScope.localizedDescription
        }
        return nil
    }

    func sendToStrava(_ id: UUID) -> String? {
        guard stravaConnected, syncTask == nil, !changingStrava,
              let walk = localWalks.first(where: { $0.id == id }), walk.syncStatus != .synced,
              !sharing.pendingDelete(id) else { return nil }
        if let reason = stravaUploadBlock(for: walk) { return reason }
        if !walk.canSync {
            var requested = walk
            requested.stravaRequestedManually = true
            do { try save(requested) }
            catch { return AppLanguage.text("Nie udało się zapisać statusu wysyłki do Strava.") }
        }
        syncAvailable(only: id)
        return nil
    }

    func retry(_ id: UUID) {
        if let walk = localWalks.first(where: { $0.id == id }), let reason = stravaUploadBlock(for: walk) {
            notice = reason
            return
        }
        syncAvailable(only: id)
    }

    func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager === location else { return }
        refreshPermissions()
        applyTracking()
        if let pending = pendingManualStart, locationStatus != .notDetermined {
            pendingManualStart = nil
            start(pending.kind, reference: pending.reference)
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if manager === movementMonitor {
            guard monitoringMovement == true, !locations.isEmpty else { return }
            checkAfterWake(.movement)
            return
        }
        guard liveLocationTask == nil else { return }
        handleLocations(locations)
    }

    private func handleLocations(_ locations: [CLLocation]) {
        if let fix = locations.last, fix.horizontalAccuracy >= 0,
           abs(fix.timestamp.timeIntervalSinceNow) < 60 {
            lastLocation = fix
        }
        guard var draft = current else {
            if let startedAt = homeCheckStartedAt {
                homeCheckStartedAt = nil
                if let fix = locations.last,
                   AutoStartCheck.isFreshFix(fix.timestamp, requested: startedAt, now: Date()) {
                    confirmAutoStart(with: fix)
                } else {
                    logBlockedStart("Brak aktualnego punktu GPS do sprawdzenia strefy startu.")
                }
            }
            return
        }
        guard !draft.isPaused else { return }
        let count = draft.points.count
        let wasOutside = draft.outsideHome
        let previousFinishZones = draft.outsideFinishZones
        var loggedLateFirstGPS = false
        for fix in locations where fix.timestamp >= draft.runningSince && fix.timestamp <= Date() {
            let point = RoutePoint(
                date: fix.timestamp,
                coordinate: Coordinate(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude),
                altitude: fix.verticalAccuracy >= 0 ? fix.altitude : nil,
                accuracy: fix.horizontalAccuracy
            )
            let firstGPSWasLate = draft.firstGPSWarningDelay(at: point.date) == 0
            draft.add(point)
            if firstGPSWasLate, !draft.points.isEmpty {
                draft.loggedMissingInitialGPS = true
                loggedLateFirstGPS = true
                log(Self.firstGPSWarningMessage)
            }
            let isFresh = abs(fix.timestamp.timeIntervalSinceNow) < 25
            if isFresh && settings.automaticEnd {
                let atHome = draft.observeHome(point, settings: settings)
                let zone = draft.enteredFinishZone(point, zones: settings.finishZones ?? [])
                if draft.automaticFinishFloor(at: fix.timestamp) != nil {
                    if atHome || zone != nil {
                        current = draft
                        finish(at: fix.timestamp, reason: atHome ? "Zakończono po powrocie do domu."
                               : "Zakończono po wejściu do strefy. " + (zone?.name ?? ""))
                        return
                    }
                }
            }
        }
        let zoneStateChanged = wasOutside != draft.outsideHome || previousFinishZones != draft.outsideFinishZones
        if draft.points.count != count || zoneStateChanged {
            current = draft
            if count == 0, !draft.points.isEmpty {
                firstGPSWarning?.cancel()
                firstGPSWarning = nil
            }
            if loggedLateFirstGPS || zoneStateChanged || Date().timeIntervalSince(lastDraftSave) >= 12 {
                saveDraft(draft)
                updateLiveActivity()
            }
        }
        if current?.pendingWiFiFinish != true || !finishForWiFi() { evaluateSteps() }
    }

    func locationManager(_ manager: CLLocationManager, didStartMonitoringFor region: CLRegion) {
        if isCurrentHomeRegion(region) { manager.requestState(for: region) }
    }

    func locationManager(_ manager: CLLocationManager, didDetermineState state: CLRegionState, for region: CLRegion) {
        guard isCurrentHomeRegion(region), state != .unknown else { return }
        updateHomePresence(state == .inside)
    }

    func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        if isCurrentHomeRegion(region) { updateHomePresence(true) }
    }

    func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        if isCurrentHomeRegion(region) { updateHomePresence(false, exitEvent: true) }
    }

    func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError error: Error) {
        guard let region, isCurrentHomeRegion(region) else { return }
        homeRegion = nil
        isAtHome = false
        if settings.autoStart { logOnce("Autostart. iOS nie mógł monitorować strefy domu.") }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if manager === movementMonitor {
            if monitoringMovement == true { logOnce("Autostart. Brak danych o zmianie położenia.") }
            return
        }
        let checkingStartZone = homeCheckStartedAt != nil
        homeCheckStartedAt = nil
        refreshPermissions()
        if checkingStartZone {
            logBlockedStart(isLocationAllowed && preciseLocation
                            ? "Brak aktualnego punktu GPS do sprawdzenia strefy startu."
                            : "Brak dokładnego dostępu do lokalizacji przed autostartem.")
        }
        applyTracking()
    }

    private func updateHomePresence(_ inside: Bool, exitEvent: Bool = false) {
        let leftHome = isAtHome && !inside
        isAtHome = inside
        if inside {
            cancelHomeCheck()
        } else if current == nil && (leftHome || exitEvent) {
            checkAfterWake(.homeExit)
        } else {
            evaluateSteps()
        }
    }

    private func confirmAutoStart(with fix: CLLocation) {
        guard detectsSteps, mayStartOnCurrentNetwork() else { return }
        guard CLLocationCoordinate2DIsValid(fix.coordinate), fix.horizontalAccuracy >= 0 else {
            logBlockedStart("Brak aktualnego punktu GPS do sprawdzenia strefy startu.")
            return
        }
        let coordinate = Coordinate(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude)
        guard settings.permitsAutoStart(at: coordinate, accuracy: fix.horizontalAccuracy) else {
            logBlockedStart("Poza dozwolonym obszarem lub niepewna pozycja przy granicy strefy.")
            return
        }
        // A fresh, unambiguous outside fix supersedes stale region state.
        isAtHome = false
        start(settings.defaultKind, automatic: true)
    }

    private func cancelHomeCheck() {
        guard homeCheckStartedAt != nil else { return }
        homeCheckStartedAt = nil
        location.stopUpdatingLocation()
    }

    private func refreshPermissions() {
        locationStatus = location.authorizationStatus
        preciseLocation = location.accuracyAuthorization == .fullAccuracy
        motionStatus = CMPedometer.authorizationStatus()
    }

    private func applyTracking() {
        guard started else { return }
        let canRecord = current?.isPaused == false && isLocationAllowed && preciseLocation
        let detects = detectsSteps
        updateMovementMonitoring(armed: detects)
        if !detects || current != nil {
            endWakeCheck()
            logNextStepCount = false
            if current == nil, homeCheckStartedAt != nil, (!isLocationAllowed || !preciseLocation) {
                logBlockedStart("Brak dokładnego dostępu do lokalizacji przed autostartem.")
            }
            cancelHomeCheck()
        }
        updateFirstGPSWarning()
        let automaticRecording = canRecord && current?.automatic == true
        updateAlwaysAuthorization(needed: locationStatus == .authorizedAlways && (detects || automaticRecording))
        if recordsLocation != canRecord {
            recordsLocation = canRecord
            if let draft = current, canRecord {
                startRecordingLocations(for: draft)
            } else {
                liveLocationTask?.cancel()
                liveLocationTask = nil
                location.stopUpdatingLocation()
                location.showsBackgroundLocationIndicator = false
                location.allowsBackgroundLocationUpdates = false
            }
        }

        updateHomeRegion(enabled: detects || (canRecord && settings.automaticEnd && settings.finishAtHome))
        let needsSteps = (detects || current != nil)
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

    private func updateMovementMonitoring(armed: Bool) {
        let needed = AutoStartCheck.shouldMonitor(armed: armed, always: locationStatus == .authorizedAlways,
            recording: current != nil, supported: CLLocationManager.significantLocationChangeMonitoringAvailable())
        guard needed != monitoringMovement else { return }
        monitoringMovement = needed
        if needed {
            movementMonitor.startMonitoringSignificantLocationChanges()
        } else {
            movementMonitor.stopMonitoringSignificantLocationChanges()
        }
    }

    private func checkAfterWake(_ reason: AutoStartCheck.Trigger) {
        guard current == nil, settings.autoStart else { return }
        refreshPermissions()
        guard detectsSteps else {
            if !canDetect || locationStatus != .authorizedAlways {
                logOnce("Autostart w tle wymaga ruchu i dokładnej lokalizacji „Zawsze”.")
            }
            return
        }
        let now = Date()
        if wifiStatus == true {
            // Do not spend a background task waiting on Wi-Fi. Its loss can
            // trigger a new check, and monitoring remains armed meanwhile.
            endWakeCheck()
            logOnce(reason.rawValue)
            logNextStepCount = true
            evaluatePromptly()
            return
        }
        if wakeCheck?.isValid(at: now) != true {
            endWakeCheck()
            let check = AutoStartCheck(started: now)
            wakeCheck = check
            // Complete the asynchronous pedometer and zone check within the
            // system's budget. No keep-alive or continuous location subscription.
            wakeBudget = UIApplication.shared.beginBackgroundTask(withName: "ShibaWalk.AutoStart") { [weak self] in
                Task { @MainActor in
                    guard let self, self.wakeCheck?.id == check.id else { return }
                    self.endWakeCheck()
                }
            }
            wakeRetry = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(AutoStartCheck.retrySeconds))
                    self?.retryWakeCheck(check)
                    try await Task.sleep(for: .seconds(AutoStartCheck.lifetime - AutoStartCheck.retrySeconds))
                    if self?.wakeCheck?.id == check.id { self?.endWakeCheck() }
                } catch { return }
            }
        }
        logOnce(reason.rawValue)
        logNextStepCount = true
        nextHomeCheck = .distantPast
        evaluatePromptly()
    }

    private func retryWakeCheck(_ check: AutoStartCheck) {
        guard wakeCheck?.id == check.id, current == nil, detectsSteps, check.isValid(at: Date()),
              wifiStatus != true, homeCheckStartedAt == nil else { return }
        logNextStepCount = true
        nextHomeCheck = .distantPast
        evaluatePromptly()
    }

    private func endWakeCheck() {
        wakeCheck = nil
        wakeRetry?.cancel()
        wakeRetry = nil
        if wakeBudget != .invalid {
            UIApplication.shared.endBackgroundTask(wakeBudget)
            wakeBudget = .invalid
        }
    }

    private func evaluatePromptly() {
        nextEvaluation = .distantPast
        if evaluating { evaluateAfterCurrentQuery = true }
        else { evaluateSteps() }
    }

    private func updateAlwaysAuthorization(needed: Bool) {
        guard #available(iOS 18.0, *) else { return }
        if needed {
            // Reserve Always authorization while autostart is armed, without requesting location updates.
            if alwaysAuthorizationSession == nil {
                alwaysAuthorizationSession = CLServiceSession(authorization: .always)
            }
        } else {
            (alwaysAuthorizationSession as? CLServiceSession)?.invalidate()
            alwaysAuthorizationSession = nil
        }
    }

    private func startRecordingLocations(for draft: Recording) {
        if #available(iOS 18.0, *), draft.automatic, locationStatus == .authorizedAlways {
            startLiveLocations(for: draft.id)
        } else {
            startStandardLocationUpdates()
        }
    }

    @available(iOS 18.0, *)
    private func startLiveLocations(for id: UUID) {
        liveLocationTask = Task { [weak self] in
            do {
                for try await update in CLLocationUpdate.liveUpdates(.fitness) {
                    guard !Task.isCancelled, let self, self.current?.id == id, self.current?.isPaused == false else { return }
                    if let fix = update.location {
                        self.handleLocations([fix])
                    } else {
                        if update.insufficientlyInUse {
                            Self.routeLog.notice("Core Location is waiting for background authorization.")
                        }
                        self.evaluateSteps()
                    }
                }
            } catch {
                if !Task.isCancelled { Self.routeLog.error("Live route updates ended with a Core Location error.") }
            }
            guard !Task.isCancelled, let self, self.current?.id == id, self.current?.isPaused == false else { return }
            self.liveLocationTask = nil
            self.startStandardLocationUpdates()
        }
    }

    private func startStandardLocationUpdates() {
        location.desiredAccuracy = kCLLocationAccuracyBest
        location.distanceFilter = kCLDistanceFilterNone
        location.pausesLocationUpdatesAutomatically = false
        location.allowsBackgroundLocationUpdates = true
        location.showsBackgroundLocationIndicator = true
        location.startUpdatingLocation()
    }

    private func updateHomeRegion(enabled: Bool) {
        let monitored = location.monitoredRegions.first(where: { $0.identifier == homeRegionID })
        guard enabled, let home = settings.home, preciseLocation,
              locationStatus == .authorizedAlways,
              CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else {
            if let region = homeRegion ?? monitored { location.stopMonitoring(for: region) }
            homeRegion = nil
            isAtHome = false
            return
        }

        let radius = min(Double(settings.homeRadius), location.maximumRegionMonitoringDistance)
        guard radius > 0 else { return }
        let center = CLLocationCoordinate2D(latitude: home.latitude, longitude: home.longitude)
        if let region = (homeRegion ?? monitored) as? CLCircularRegion,
           region.center.latitude == center.latitude, region.center.longitude == center.longitude,
           region.radius == radius, region.notifyOnExit {
            homeRegion = region
            return
        }
        if let region = homeRegion ?? monitored { location.stopMonitoring(for: region) }
        isAtHome = false
        let region = CLCircularRegion(center: center, radius: radius, identifier: homeRegionID)
        region.notifyOnExit = true
        homeRegion = region
        location.startMonitoring(for: region)
    }

    private func isCurrentHomeRegion(_ region: CLRegion) -> Bool {
        guard let active = homeRegion, let region = region as? CLCircularRegion else { return false }
        return region.identifier == active.identifier && region.radius == active.radius
            && region.center.latitude == active.center.latitude && region.center.longitude == active.center.longitude
    }

    private func evaluateSteps() {
        let now = Date()
        if current?.pendingWiFiFinish == true, finishForWiFi(at: now) { return }
        if let check = wakeCheck, !check.isValid(at: now) { endWakeCheck() }
        if let since = homeCheckStartedAt, now.timeIntervalSince(since) >= 15 {
            cancelHomeCheck()
            logBlockedStart("Brak aktualnego punktu GPS do sprawdzenia strefy startu.")
        }
        guard hasMotionUpdates, !evaluating, now >= nextEvaluation else { return }
        let draft = current
        guard draft != nil || (detectsSteps && homeCheckStartedAt == nil) else { return }
        let configuration = settings
        let startFrom = autoStartFrom
        evaluating = true
        nextEvaluation = now.addingTimeInterval(8)
        Task {
            defer {
                evaluating = false
                if evaluateAfterCurrentQuery {
                    evaluateAfterCurrentQuery = false
                    evaluateSteps()
                }
            }
            if let draft {
                await evaluateRecording(draft, at: now, configuration: configuration)
            } else {
                let from = max(now.addingTimeInterval(-configuration.startWindow), startFrom)
                let result = await steps(from: from, to: now)
                guard settings == configuration, current == nil, autoStartFrom == startFrom, detectsSteps,
                      !evaluateAfterCurrentQuery, Date().timeIntervalSince(now) < 15 else { return }
                guard let count = result else {
                    if logNextStepCount { logOnce("Autostart. Brak odczytu kroków.") }
                    return
                }
                if logNextStepCount {
                    logNextStepCount = false
                    logOnce("Autostart. Kroki \(count)/\(configuration.startSteps) w ciągu \(configuration.startMinutes) min.")
                }
                if configuration.shouldStart(steps: count) { tryAutoStart(count: count) }
                else { lastStartBlock = nil }
            }
        }
    }

    private func evaluateRecording(_ draft: Recording, at now: Date, configuration: DetectionSettings) async {
        var total = 0
        for interval in draft.activeIntervals(until: now) {
            guard let count = await steps(from: interval.start, to: interval.end) else { return }
            total += count
        }
        guard current?.id == draft.id, current?.runningSince == draft.runningSince,
              current?.isPaused == draft.isPaused else { return }
        recordingSteps = total
        let from = now.addingTimeInterval(-configuration.stopWindow)
        guard !draft.isPaused, configuration.automaticEnd, configuration.autoFinish, draft.runningSince <= from,
              let floor = draft.automaticFinishFloor(at: now), let count = await steps(from: from, to: now), configuration.shouldFinish(steps: count) else { return }
        let cutoff = await StepCutoff.locate(
            startedAt: draft.runningSince, windowStart: from, now: now, recentCount: count
        ) { from, to in await self.steps(from: from, to: to) }
        guard let end = cutoff, current?.id == draft.id, current?.runningSince == draft.runningSince,
              current?.isPaused == false, settings == configuration else { return }
        finish(at: max(end, floor), reason: "Zakończono po bezruchu. Mniej niż \(configuration.stopSteps) kroków przez \(configuration.stopMinutes) min.")
    }

    private func tryAutoStart(count: Int) {
        guard detectsSteps else { return }
        let now = Date()
        let network = wifiStatus
        switch AutoStartCheck.decision(settings: settings, count: count, wifi: network,
                                       cachedInside: isAtHome, recheckHome: wakeCheck?.isValid(at: now) == true) {
        case .wait:
            if network == true { logBlockedStart("Połączenie z Wi-Fi.") }
            else if network == nil { logBlockedStart("Oczekiwanie na stan Wi-Fi.") }
            else if isAtHome { logBlockedStart("Strefa domu.") }
            return
        case .start:
            start(settings.defaultKind, automatic: true)
            return
        case .checkPosition:
            break
        }
        guard homeCheckStartedAt == nil, now >= nextHomeCheck else { return }
        nextHomeCheck = now.addingTimeInterval(45)
        homeCheckStartedAt = now
        location.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        location.requestLocation()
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
            notice = AppLanguage.text("Nie udało się zapisać postępu trasy.")
        }
    }

    private func save(_ walk: Walk) throws {
        guard let index = localWalks.firstIndex(where: { $0.id == walk.id }) else { return }
        var latest = walk
        latest.sharingAssignment = localWalks[index].sharingAssignment
        latest.fitnessExport = localWalks[index].fitnessExport
        try journal.save(latest)
        localWalks[index] = latest
    }

    private func syncAvailable(only: UUID? = nil, includingFailed: Bool = false) {
        guard !sharing.accountResetPending, stravaConnected else { return }
        guard syncTask == nil, !changingStrava else { return }
        let queue = localWalks.filter { walk in
            guard !sharing.pendingDelete(walk.id), walk.canSync, stravaUploadBlock(for: walk) == nil else { return false }
            if let only { return walk.id == only }
            guard settings.automaticStrava || walk.uploadID != nil || walk.stravaID != nil else { return false }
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
                if only != nil || settings.automaticStrava || walk.uploadID != nil || walk.stravaID != nil {
                    await sync(walk)
                }
                syncing.remove(walk.id)
            }
            // Include a walk that finished while this batch was running.
            if settings.automaticStrava, let newWalk = localWalks.first(where: { record in
                record.canSync && record.syncStatus == .pending && stravaUploadBlock(for: record) == nil
                    && !queue.contains(where: { $0.id == record.id })
            }), !Task.isCancelled {
                let id = newWalk.id
                Task { syncAvailable(only: id) }
            }
        }
    }

    private func sync(_ original: Walk) async {
        guard original.canSync, !sharing.pendingDelete(original.id) else { return }
        var walk = original
        do {
            guard let athlete = strava.athleteID else { throw Strava.Failure.disconnected }
            guard walk.athleteID == nil || walk.athleteID == athlete else { throw Strava.Failure.wrongAthlete }
            walk.athleteID = athlete
            walk.syncMessage = nil
            try save(walk)

            if walk.stravaID == nil && walk.uploadID == nil {
                try Task.checkCancellation()
                guard stravaUploadBlock(for: walk) == nil else { return }
                if stravaMuteFollowers && walk.stravaMutePending != true {
                    walk.stravaMutePending = true
                    try save(walk)
                }
                let result = try await strava.createUpload(walk: walk, file: FIT.encode(walk, heart: []))
                try apply(result, to: &walk)
            }

            for delay in [2, 4, 8] where walk.stravaID == nil {
                guard let id = walk.uploadID else { throw Strava.Failure.invalidResponse }
                try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
                try apply(try await strava.checkUpload(id), to: &walk)
            }

            if let activity = walk.stravaID, walk.stravaMutePending == true {
                try Task.checkCancellation()
                try await strava.muteActivity(activity)
                walk.stravaMutePending = nil
                walk.syncStatus = .synced
                walk.retryOnConnection = false
                try save(walk)
            }
        } catch {
            guard !Task.isCancelled else { return }
            walk.syncStatus = .failed
            if walk.stravaID != nil && walk.stravaMutePending == true {
                walk.syncMessage = AppLanguage.text("Spacer jest w Stravie. Wyciszenie nie powiodło się. %@", error.localizedDescription)
            } else {
                walk.syncMessage = error.localizedDescription
            }
            walk.retryOnConnection = (error as? Strava.Failure)?.retryable ?? (error as? URLError != nil)
            do { try save(walk) }
            catch { notice = AppLanguage.text("Nie udało się zapisać statusu wysyłki do Strava.") }
        }
    }

    private func apply(_ upload: Strava.Upload, to walk: inout Walk) throws {
        if let activity = upload.activityID, activity > 0 {
            walk.stravaID = activity
            walk.syncStatus = walk.stravaMutePending == true ? .processing : .synced
        } else if let message = upload.error, !message.isEmpty {
            // Strava can report a duplicate after a request succeeded but its response was lost.
            if message.localizedCaseInsensitiveContains("duplicate"),
               let match = message.range(of: #"(?i)activity\s+\d+"#, options: .regularExpression),
               let id = Int64(message[match].split(whereSeparator: \.isWhitespace).last ?? "") {
                walk.stravaID = id
                walk.syncStatus = walk.stravaMutePending == true ? .processing : .synced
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
    }

    private func schedulePolling() {
        pollTask?.cancel()
        guard UIApplication.shared.applicationState == .active,
              localWalks.contains(where: { $0.canSync && $0.syncStatus == .processing }) else { return }
        pollTask = Task {
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            guard !Task.isCancelled, UIApplication.shared.applicationState == .active,
                  let walk = localWalks.first(where: { $0.canSync && $0.syncStatus == .processing }) else { return }
            syncAvailable(only: walk.id)
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
