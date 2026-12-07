import BackgroundTasks
import Combine
import CryptoKit
import Foundation
import UIKit

@MainActor
final class WalkSharing: ObservableObject {
    static let refreshID = "pl.shibawalk.personal.sharing-refresh"
    private static let consentVersion = 2

    private struct Deletion: Codable {
        let id: UUID
        let assignment: WalkSharingAssignment
    }

    private struct State: Codable {
        let account: UUID
        var name: String
        var enabled = false
        var selectedDog: UUID?
        var groups: [SharingGroup] = []
        var uploaded: Set<UUID> = []
        var deletions: [UUID: Deletion] = [:]
        var acceptedTermsVersion: Int?
        var historyCutoff: Date?
        var appTermsAccepted: Bool?
        var reviewProjectHost: String?
        var erasureCutoff: Date?
    }

    private struct Feed: Codable {
        let account: UUID
        let dog: UUID
        var rows: [UUID: SharingRow] = [:]
        var revision: Int64 = 0
        var hasActivityHistory: Bool?
        var older: HistoryCursor?
    }

    private struct HistoryCursor: Codable, Equatable {
        let time: String
        let id: UUID
    }

    private struct FeedPage: Decodable {
        let head: Int64
        let older: HistoryCursor?
        let rows: [SharingRow]
    }

    private struct UploadResult: Decodable {
        let id: UUID
        let uploaded: Bool?
    }

    private struct SyncState: Decodable {
        let erasedAt: TimeInterval?
        let admin: Bool
        let groups: [SharingGroup]
    }

    @Published private var state: State?
    @Published private(set) var launchAuthorized = false
    @Published private(set) var canResetLocalAccount = false
    @Published private(set) var peers: [Walk] = []
    @Published private(set) var isAdmin = false
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var syncError: String?
    @Published private(set) var lastSync: Date?

    private let productionAPI: SharingAPI?
    private let reviewAPI: SharingAPI?
    private let productionSessionKey = "session"
    private let reviewSessionKey = "review-session"
    private var sessionKey: String { isReviewAccount ? reviewSessionKey : productionSessionKey }
    private var api: SharingAPI? {
        guard let host = state?.reviewProjectHost else { return productionAPI }
        return reviewAPI?.configuration.url.host == host ? reviewAPI : nil
    }
    private let journal: Journal
    private var session: SharingSession?
    private var refresh: Task<SharingSession, Error>?
    private var syncTask: Task<Bool, Never>?
    private var followUp = false
    private var feed: Feed?
    private var decodedDog: UUID?
    private var decodedPeers: [UUID: (revision: Int64, walk: Walk)] = [:]
    private var cache: [UUID: SharingRow] { feed?.rows ?? [:] }
    private var lease = UIBackgroundTaskIdentifier.invalid
    private var foregroundPoll: Task<Void, Never>?
    private var active = false

    var hasOlderGroupWalks: Bool { feed?.older != nil }
    var accountResetPending: Bool { journal.accountResetPending }
    var available: Bool { api != nil }
    var appleSignInAvailable: Bool { productionAPI != nil && !isReviewAccount }
    var reviewSignInAvailable: Bool { reviewAPI != nil && (state == nil || isReviewAccount) }
    var isReviewAccount: Bool { state?.reviewProjectHost != nil }
    var enabled: Bool { !journal.accountResetPending && state?.enabled == true && api != nil }
    var name: String { state?.name ?? "" }
    var groups: [SharingGroup] { state?.groups ?? [] }
    var selectedDog: UUID? { state?.selectedDog }
    var appTermsAccepted: Bool { !journal.accountResetPending && state?.appTermsAccepted == true }
    var hasAccount: Bool { session != nil && state != nil }
    var needsTermsUpdate: Bool { enabled && state?.acceptedTermsVersion != Self.consentVersion }
    var onHistoricalAssignment: ((UUID, WalkSharingAssignment) throws -> Walk?)?
    var localJournal: (() -> [Walk])?
    var onLocalRemoval: ((UUID) throws -> Void)?
    var onActivityErasure: ((UUID, Date) throws -> Void)?
    var onAccountRemoval: (() async throws -> Void)?
    var hasLegacySettings: (() -> Bool)?

    init(journal: Journal) {
        self.journal = journal
        let production = SharingConfiguration.fromBundle()
        productionAPI = production.map(SharingAPI.init)
        if let productionHost = production?.url.host?.lowercased(),
           let review = SharingConfiguration.fromBundle(prefix: "SharingReview"),
           let reviewHost = review.url.host?.lowercased(), reviewHost.hasSuffix(".supabase.co"),
           reviewHost != productionHost,
           review.publishableKey != production?.publishableKey {
            reviewAPI = SharingAPI(review)
        } else {
            reviewAPI = nil
        }
        let stored = try? journal.loadSharingState(State.self)
        state = stored
        let savedSession = SharingKeychain.read(sessionKey).flatMap { try? JSONDecoder().decode(SharingSession.self, from: $0) }
        if let stored, stored.account == savedSession?.user.id { session = savedSession }
        canResetLocalAccount = journal.accountResetPending || (isReviewAccount && api == nil)
        restoreFeed()
    }

    func assignment() -> WalkSharingAssignment? {
        guard enabled, let account = state?.account, let dog = selectedDog else { return nil }
        return WalkSharingAssignment(dog: dog, author: account)
    }

    func includes(_ assignment: WalkSharingAssignment?) -> Bool {
        guard enabled, let assignment else { return false }
        return assignment.author == state?.account && groups.contains { $0.id == assignment.dog }
    }

    func isOwn(_ walk: Walk) -> Bool {
        guard let assignment = walk.sharingAssignment else { return true }
        return assignment.author == state?.account
    }

    func isUploaded(_ walk: Walk) -> Bool {
        guard let assignment = walk.sharingAssignment else { return false }
        return cache[walk.id] != nil || (assignment.author == state?.account && state?.uploaded.contains(walk.id) == true)
    }

    func isDuplicate(_ walk: Walk) -> Bool { cache[walk.id]?.duplicate == true }

    func caregiver(for walk: Walk) -> String {
        if isOwn(walk) { return AppLanguage.text("Ty") }
        return cache[walk.id]?.displayName ?? AppLanguage.text("Opiekun")
    }

    func report(_ message: String?) { error = message }

    private struct AppAccount: Decodable {
        let accepted: Bool
        let name: String?
        let erasedAt: TimeInterval?
        let admin: Bool
    }

    func restoreLaunchSession() async {
        if journal.accountResetPending {
            await operation { try await finishLocalAccountReset() }
            return
        }
        guard appTermsAccepted, !launchAuthorized, let api, !busy else { return }
        await operation {
            do {
                let credentials = try await validSession()
                let profile: AppAccount = try await api.call("open_account", credentials, [
                    "p_accept": false, "p_name": AppLanguage.text("Opiekun")
                ])
                guard profile.accepted else {
                    canResetLocalAccount = true
                    throw SharingError.invalidSession
                }
                if let erased = profile.erasedAt { try applyActivityErasure(erased, account: credentials.user.id) }
                isAdmin = profile.admin && !isReviewAccount
                launchAuthorized = true
            } catch SharingError.invalidSession {
                canResetLocalAccount = true
                throw SharingError.invalidSession
            } catch {
                // Stored consent permits local use on a device with no network.
                guard error is URLError || (error as? SharingError) == .server else { throw error }
                launchAuthorized = true
            }
        }
    }

    func resetLocalAccount() async {
        guard (canResetLocalAccount || isReviewAccount), !busy else { return }
        await operation {
            if !journal.accountResetPending { try journal.beginAccountReset() }
            try await finishLocalAccountReset()
        }
    }

    private func finishLocalAccountReset() async throws {
        canResetLocalAccount = true
        launchAuthorized = false
        peers = []
        isAdmin = false
        guard let onAccountRemoval else { throw SharingError.unavailable }
        try await onAccountRemoval()
        try journal.clearSharingFeed()
        try journal.clearSharingState()
        let removesSyncedKeys = journal.accountResetRemovesSyncedKeys
        try journal.endAccountReset()
        clearAccount(removesSyncedKeys: removesSyncedKeys)
        canResetLocalAccount = false
    }

    func signInForLaunch(token: String, nonce: String, acceptsTerms: Bool) async {
        guard appleSignInAvailable, let productionAPI, !journal.accountResetPending else { return }
        await operation {
            let credentials = try await productionAPI.signIn(token: token, nonce: nonce)
            try await finishSignIn(credentials, api: productionAPI, reviewHost: nil, acceptsTerms: acceptsTerms)
        }
    }

    func signInForReview(email: String, password: String, acceptsTerms: Bool) async {
        guard reviewSignInAvailable, let reviewAPI, let host = reviewAPI.configuration.url.host,
              !journal.accountResetPending, acceptsTerms || appTermsAccepted else { return }
        await operation {
            if state == nil {
                guard hasLegacySettings?() == false, !journal.hasSharingState,
                      try journal.recent().isEmpty, try journal.draft() == nil, try journal.events().isEmpty else {
                    error = AppLanguage.text("Aby otworzyć demo, użyj iPhone’a bez danych ShibaWalk.")
                    return
                }
            }
            let credentials: SharingSession
            do { credentials = try await reviewAPI.signIn(email: email, password: password) }
            catch SharingError.invalidSession {
                error = AppLanguage.text("Sprawdź dane logowania do konta demonstracyjnego.")
                return
            }
            try await finishSignIn(credentials, api: reviewAPI, reviewHost: host, acceptsTerms: acceptsTerms)
        }
    }

    private func finishSignIn(_ credentials: SharingSession, api: SharingAPI, reviewHost: String?,
                              acceptsTerms: Bool) async throws {
        let account = credentials.user.id
        if let state, state.account != account || state.reviewProjectHost != reviewHost {
            canResetLocalAccount = true
            error = AppLanguage.text("Na tym iPhonie są dane innego konta ShibaWalk.")
            return
        }
        let profile: AppAccount = try await api.call("open_account", credentials, [
            "p_accept": acceptsTerms, "p_name": AppLanguage.text("Opiekun")
        ])
        guard profile.accepted else {
            if var next = state {
                next.appTermsAccepted = false
                try save(next)
            }
            throw SharingError.denied
        }
        var next = state ?? State(account: account, name: profile.name ?? "", reviewProjectHost: reviewHost)
        next.appTermsAccepted = true
        // Persist the backend before its credentials so an interrupted login cannot cross projects.
        try save(next)
        try storeSession(credentials)
        if let erased = profile.erasedAt { try applyActivityErasure(erased, account: account) }
        isAdmin = profile.admin && reviewHost == nil
        canResetLocalAccount = false
        launchAuthorized = true
    }

    func eraseActivities() async -> Bool {
        guard launchAuthorized, let api, !busy else { return false }
        var completed = false
        await operation {
            let credentials = try await validSession()
            let erased: TimeInterval = try await api.call("erase_activities", credentials)
            try applyActivityErasure(erased, account: credentials.user.id)
            completed = true
        }
        return completed
    }

    private func applyActivityErasure(_ erased: TimeInterval, account: UUID) throws {
        guard var next = state, next.account == account else { throw SharingError.invalidSession }
        let cutoff = Date(timeIntervalSince1970: erased)
        if next.erasureCutoff != cutoff {
            next.erasureCutoff = cutoff
            next.uploaded.removeAll()
            try save(next)
        }
        try onActivityErasure?(account, cutoff)
    }

    func enable(name: String) async {
        guard let api, launchAuthorized else { return }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...60).contains(name.count) else { return }
        await operation {
            let newSession = try await validSession()
            let account = newSession.user.id
            guard var next = state, next.account == account else { throw SharingError.invalidSession }
            next.name = name
            try await api.change("profile", newSession, ["p_name": name, "p_consent_version": Self.consentVersion])
            next.groups = try await api.call("groups", newSession)
            if !next.groups.contains(where: \.personal) {
                let pendingKey = "pending-dog-\(account)"
                let allocation = SharingKeychain.read(pendingKey).flatMap {
                    try? JSONDecoder().decode(PendingDog.self, from: $0)
                }
                let pending: PendingDog
                if let allocation {
                    pending = allocation
                } else {
                    let dog = UUID()
                    let key = SharingCrypto.randomBytes()
                    pending = PendingDog(id: dog, key: key,
                                         envelope: try SharingCrypto.wrapForAdmin(key, dog: dog, publicKey: api.configuration.adminPublicKey))
                    try SharingKeychain.write(JSONEncoder().encode(pending), to: pendingKey)
                }
                try storeGroupKey(pending.key, dog: pending.id, account: account)
                do {
                    try await api.change("create_dog", newSession, ["p_id": pending.id.uuidString, "p_admin_key": pending.envelope,
                                  "p_key_hash": SharingCrypto.digest(pending.key.base64EncodedString())])
                } catch {
                    // Another device may already have created this account's private group.
                    let groups: [SharingGroup] = try await api.call("groups", newSession)
                    guard groups.contains(where: \.personal) else { throw error }
                }
                next.groups = try await api.call("groups", newSession)
                SharingKeychain.erase(pendingKey)
            }
            next.selectedDog = next.groups.first(where: { $0.id == next.selectedDog })?.id ?? next.groups.first?.id
            next.enabled = true
            updateTerms(in: &next)
            try save(next)
            restoreFeed()
        }
    }

    func acceptUpdatedTerms() async {
        guard let api, needsTermsUpdate, let account = state?.account else { return }
        await operation {
            let credentials = try await validSession()
            guard var next = state, next.account == account, credentials.user.id == account else {
                throw SharingError.invalidSession
            }
            try await api.change("profile", credentials, ["p_name": next.name, "p_consent_version": Self.consentVersion])
            updateTerms(in: &next)
            try save(next)
        }
    }

    private func updateTerms(in next: inout State) {
        if next.acceptedTermsVersion != Self.consentVersion {
            next.acceptedTermsVersion = Self.consentVersion
            next.historyCutoff = next.historyCutoff ?? Date()
        }
    }

    func pause() {
        guard !busy, var next = state else { return }
        next.enabled = false
        do {
            try save(next)
            syncTask?.cancel()
            foregroundPoll?.cancel()
            foregroundPoll = nil
            peers = []
            feed = nil
            syncError = nil
            lastSync = nil
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshID)
            // An already requested deletion still needs to reach the cloud.
            kick()
        } catch { showSyncError() }
    }

    func deleteAccount(code: String, identityToken: String, nonce: String) async {
        guard !isReviewAccount, let api else { return }
        await operation {
            let credentials = try await validSession()
            try await api.deleteAccount(code: code, identityToken: identityToken, nonce: nonce, session: credentials)
            try journal.beginAccountReset(removesSyncedKeys: true)
            try await finishLocalAccountReset()
        }
    }

    func choose(_ id: UUID) {
        guard !busy, var next = state, id != selectedDog, groups.contains(where: { $0.id == id }) else { return }
        next.selectedDog = id
        do {
            try save(next)
            peers = []
            feed = nil
            kick()
        } catch { showSyncError() }
    }

    func invite() async -> String? {
        var result: String?
        await operation {
            guard let api, let assignment = assignment() else { throw SharingError.unavailable }
            let key = try groupKey(assignment.dog, account: assignment.author)
            let invite = SharingInvite(dog: assignment.dog, key: key, reviewProjectHost: state?.reviewProjectHost)
            let credentials = try await validSession()
            try await api.change("invite", credentials,
                                 ["p_dog": assignment.dog.uuidString, "p_token_hash": SharingCrypto.digest(invite.token)])
            result = try invite.code()
        }
        return result
    }

    func join(_ code: String) async {
        await operation(invalidInvite: true) {
            guard let api, var next = state, enabled else { throw SharingError.unavailable }
            let invite = try SharingInvite(code: code)
            guard invite.belongs(toReviewProject: next.reviewProjectHost) else { throw SharingError.invalidInvite }
            let credentials = try await validSession()
            // Keep the key staged on this phone until membership is confirmed. An interrupted
            // response can be recovered on the next sync without reusing the invitation.
            let stage = stagedKeyName(invite.dog, account: credentials.user.id)
            try SharingKeychain.write(invite.key, to: stage)
            do {
                try await api.change("join", credentials, ["p_dog": invite.dog.uuidString, "p_token": invite.token])
            } catch {
                let joined: [SharingGroup] = try await api.call("groups", credentials)
                guard joined.contains(where: { $0.id == invite.dog && $0.keyHash == SharingCrypto.digest(invite.key.base64EncodedString()) }) else {
                    SharingKeychain.erase(stage)
                    throw error
                }
            }
            next.groups = try await api.call("groups", credentials)
            guard next.groups.contains(where: { $0.id == invite.dog && $0.keyHash == SharingCrypto.digest(invite.key.base64EncodedString()) }) else {
                SharingKeychain.erase(stage)
                throw SharingError.invalidInvite
            }
            try storeGroupKey(invite.key, dog: invite.dog, account: credentials.user.id)
            SharingKeychain.erase(stage)
            next.selectedDog = invite.dog
            try save(next)
            peers = []
            feed = nil
        }
    }

    func markForDeletion(_ walk: Walk) throws {
        guard let assignment = walk.sharingAssignment else { return }
        guard var next = state, assignment.author == next.account else { throw SharingError.denied }
        next.deletions[walk.id] = Deletion(id: walk.id, assignment: assignment)
        try save(next)
        peers.removeAll { $0.id == walk.id }
        kick()
    }

    func pendingDelete(_ id: UUID) -> Bool { state?.deletions[id] != nil }

    func becameActive() {
        active = true
        startForegroundPoll()
        kick()
    }

    func becameInactive() {
        active = false
        foregroundPoll?.cancel()
        foregroundPoll = nil
        schedule()
    }

    func kick() {
        guard !journal.accountResetPending, enabled || state?.deletions.isEmpty == false else { return }
        schedule()
        guard !busy else { return }
        if syncTask != nil {
            followUp = true
            return
        }
        _ = startSync()
    }

    func runInBackground(_ task: BGAppRefreshTask) {
        schedule()
        guard !journal.accountResetPending, !busy, enabled || state?.deletions.isEmpty == false else {
            task.setTaskCompleted(success: !busy)
            return
        }
        let work = syncTask ?? startSync()
        task.expirationHandler = { work.cancel() }
        Task { task.setTaskCompleted(success: await work.value) }
    }

    private func startForegroundPoll() {
        guard active, enabled, foregroundPoll == nil else { return }
        foregroundPoll = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) }
                catch { return }
                kick()
            }
        }
    }

    private func schedule() {
        guard !journal.accountResetPending, api != nil, enabled || state?.deletions.isEmpty == false else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private func startSync() -> Task<Bool, Never> {
        lease = UIApplication.shared.beginBackgroundTask(withName: "ShibaWalk.WalkSharing") { [weak self] in
            Task { @MainActor in
                self?.syncTask?.cancel()
                self?.endLease()
            }
        }
        let task = Task {
            defer {
                syncTask = nil
                endLease()
                if followUp {
                    followUp = false
                    kick()
                }
            }
            do {
                try await synchronize()
                try Task.checkCancellation()
                lastSync = Date()
                return true
            } catch is CancellationError {
                return false
            } catch {
                if let failure = error as? SharingError {
                    switch failure {
                    case .invalidSession:
                        launchAuthorized = false
                        canResetLocalAccount = true
                        fallthrough
                    case .denied:
                        peers = []
                        feed = nil
                        isAdmin = false
                        try? journal.clearSharingFeed()
                    default: break
                    }
                }
                showSyncError(error)
                return false
            }
        }
        syncTask = task
        return task
    }

    private func synchronize() async throws {
        guard !journal.accountResetPending, let api, let account = state?.account else { return }
        let credentials = try await validSession()
        let syncState: SyncState = try await api.call("sync_state", credentials)
        try Task.checkCancellation()
        if let cutoff = syncState.erasedAt { try applyActivityErasure(cutoff, account: account) }
        isAdmin = syncState.admin && !isReviewAccount
        for deletion in state?.deletions.values.map({ $0 }) ?? [] {
            try Task.checkCancellation()
            try await api.change("delete_walk", credentials,
                                 ["p_dog": deletion.assignment.dog.uuidString, "p_id": deletion.id.uuidString])
            try Task.checkCancellation()
            try onLocalRemoval?(deletion.id)
            if var current = feed, current.rows.removeValue(forKey: deletion.id) != nil {
                try journal.saveSharingFeed(current)
                feed = current
            }
            if var current = state {
                current.deletions.removeValue(forKey: deletion.id)
                current.uploaded.remove(deletion.id)
                try save(current)
            }
        }
        guard enabled else { return }
        let currentGroups = syncState.groups
        try Task.checkCancellation()
        if var next = state, currentGroups != next.groups {
            next.groups = currentGroups
            if !currentGroups.contains(where: { $0.id == next.selectedDog }) {
                next.selectedDog = currentGroups.first?.id
                feed = nil
                peers = []
                try journal.clearSharingFeed()
            }
            try save(next)
        }
        let historyGroup = groups.first(where: \.personal)
        let historyCutoff = state?.acceptedTermsVersion == Self.consentVersion ? state?.historyCutoff : nil
        var local = try readLocalWalks()
        var uploadFailed = false
        var uploadRecords: [[String: Any]] = []
        var hasMoreUploads = false
        var uploadBytes = 0
        for index in local.indices {
            try Task.checkCancellation()
            guard enabled, !pendingDelete(local[index].id), state?.uploaded.contains(local[index].id) != true else { continue }
            do {
                if local[index].sharingAssignment == nil, let historyGroup, let historyCutoff,
                   local[index].started <= historyCutoff {
                    // Confirm the private group's key before assigning a local walk to it.
                    _ = try groupKey(historyGroup.id, account: account)
                    let assignment = WalkSharingAssignment(dog: historyGroup.id, author: account, historical: true)
                    guard let assigned = try onHistoricalAssignment?(local[index].id, assignment) else { continue }
                    local[index] = assigned
                }
                let walk = local[index]
                guard let assignment = walk.sharingAssignment, includes(assignment) else { continue }
                if assignment.historical == true && historyCutoff == nil { continue }
                let key = try groupKey(assignment.dog, account: account)
                let ciphertext = try SharingCrypto.encrypt(walk, assignment: assignment, key: key)
                let length = ciphertext.utf8.count
                guard length <= 8_388_608 else {
                    uploadFailed = true
                    continue
                }
                let bytes = length + 500
                if uploadBytes + bytes > 8_450_000 || uploadRecords.count == 5 {
                    hasMoreUploads = !uploadRecords.isEmpty
                    break
                }
                let timestamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
                let hasPeriod = walk.started < walk.ended
                uploadRecords.append([
                    "dog": assignment.dog.uuidString, "id": walk.id.uuidString, "ciphertext": ciphertext,
                    "elapsed": Int(max(0, min(31_557_600, walk.elapsed.rounded()))),
                    "distance": Int(max(0, min(100_000_000, walk.distance.rounded()))),
                    "started": hasPeriod ? walk.started.formatted(timestamp) as Any : NSNull(),
                    "ended": hasPeriod ? walk.ended.formatted(timestamp) as Any : NSNull(),
                    "historical": assignment.historical == true
                ])
                uploadBytes += bytes
            } catch is CancellationError { throw CancellationError() }
            catch { uploadFailed = true }
        }
        if !uploadRecords.isEmpty {
            do {
                let results: [UploadResult] = try await api.call("put_walk_batch", credentials, ["p_records": uploadRecords])
                try Task.checkCancellation()
                var next = state
                for result in results {
                    switch result.uploaded {
                    case .some(true):
                        if !pendingDelete(result.id) { next?.uploaded.insert(result.id) }
                    case .some(false): try onLocalRemoval?(result.id)
                    case nil:
                        uploadFailed = true
                    }
                }
                if let next { try save(next) }
                if hasMoreUploads && !uploadFailed && active {
                    Task { [weak self] in
                        try? await Task.sleep(for: .seconds(2))
                        guard let self, active, !Task.isCancelled else { return }
                        kick()
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { uploadFailed = true }
        }
        guard let dog = selectedDog else { return }
        let key = try groupKey(dog, account: account)
        var current = feed.flatMap { $0.dog == dog && $0.account == account ? $0 : nil } ?? Feed(account: account, dog: dog)
        var changed = false
        if current.hasActivityHistory != true {
            let recent: FeedPage = try await api.call("walks_history", credentials, ["p_dog": dog.uuidString])
            try Task.checkCancellation()
            guard enabled, selectedDog == dog else { return }
            if feed == nil { current.revision = recent.head }
            current.hasActivityHistory = true
            current.older = recent.older
            for row in recent.rows where (current.rows[row.id]?.revision ?? -1) < row.revision {
                current.rows[row.id] = row
            }
            changed = true
        } else {
            // One bounded delta page per sync. A later poll continues from the saved revision.
            let page: [SharingRow] = try await api.call("walks", credentials,
                ["p_dog": dog.uuidString, "p_after": current.revision])
            try Task.checkCancellation()
            guard enabled, selectedDog == dog else { return }
            let localByID = Dictionary(uniqueKeysWithValues: local.map { ($0.id, $0) })
            for row in page {
                if row.deleted {
                    current.rows.removeValue(forKey: row.id)
                    if localByID[row.id]?.sharingAssignment?.dog == dog {
                        try onLocalRemoval?(row.id)
                        if var next = state {
                            next.uploaded.remove(row.id)
                            try save(next)
                        }
                    }
                } else if row.hidden == true {
                    current.rows.removeValue(forKey: row.id)
                } else if (current.rows[row.id]?.revision ?? -1) < row.revision {
                    current.rows[row.id] = row
                }
                current.revision = row.revision
            }
            changed = !page.isEmpty
        }
        if changed {
            try journal.saveSharingFeed(current)
            feed = current
            let currentIDs = Set((try readLocalWalks()).map(\.id))
            if rebuildPeers(excluding: currentIDs, key: key) { uploadFailed = true }
        }
        if uploadFailed { showSyncError() }
        else { syncError = nil }
    }

    func loadOlderGroupWalks() async {
        guard enabled, let api, let dog = selectedDog, let cursor = feed?.older else { return }
        await operation {
            let credentials = try await validSession()
            let older: FeedPage = try await api.call("walks_history", credentials, [
                "p_dog": dog.uuidString, "p_before_time": cursor.time, "p_before_id": cursor.id.uuidString
            ])
            guard var current = feed, current.dog == dog, current.older == cursor else { return }
            let key = try groupKey(dog, account: credentials.user.id)
            for row in older.rows where (current.rows[row.id]?.revision ?? -1) < row.revision {
                current.rows[row.id] = row
            }
            current.older = older.older
            try journal.saveSharingFeed(current)
            feed = current
            let localIDs = Set(try readLocalWalks().map(\.id))
            if rebuildPeers(excluding: localIDs, key: key) { showSyncError() }
        }
    }

    private func restoreFeed() {
        guard enabled, let dog = selectedDog, let account = state?.account,
              let stored = try? journal.loadSharingFeed(Feed.self), stored.dog == dog, stored.account == account,
              let key = try? groupKey(dog, account: account) else { return }
        feed = stored
        let local = (try? readLocalWalks()) ?? []
        if rebuildPeers(excluding: Set(local.map(\.id)), key: key) { showSyncError() }
    }

    private func readLocalWalks() throws -> [Walk] {
        if let localJournal { return localJournal() }
        return try journal.recent()
    }

    @discardableResult
    private func rebuildPeers(excluding localIDs: Set<UUID>, key: Data) -> Bool {
        if decodedDog != feed?.dog {
            decodedDog = feed?.dog
            decodedPeers.removeAll()
        }
        var downloaded: [UUID: (revision: Int64, walk: Walk)] = [:]
        var failed = false
        for row in cache.values where !localIDs.contains(row.id) && !pendingDelete(row.id) {
            guard let ciphertext = row.ciphertext, let assignment = row.assignment else { continue }
            if let existing = decodedPeers[row.id], existing.revision == row.revision {
                downloaded[row.id] = existing
                continue
            }
            do {
                let walk = try SharingCrypto.decrypt(ciphertext, id: row.id, assignment: assignment, key: key)
                downloaded[row.id] = (row.revision, walk)
            } catch { failed = true }
        }
        decodedPeers = downloaded
        peers = downloaded.values.map(\.walk)
        return failed
    }

    func discover<T: Decodable>(_ name: String, _ args: [String: Any] = [:], authenticated: Bool = false,
                               preferAccount: Bool = false) async throws -> T {
        guard let api else { throw SharingError.unavailable }
        let credentials: SharingSession?
        if authenticated { credentials = try await validSession() }
        else if preferAccount && hasAccount { credentials = try? await validSession() }
        else { credentials = nil }
        return try await api.discover(name, credentials, args)
    }

    func changeDiscovery(_ name: String, _ args: [String: Any]) async throws {
        guard let api else { throw SharingError.unavailable }
        try await api.changeDiscovery(name, validSession(), args)
    }

    func adminStats() async throws -> SharingAdminStats {
        guard isAdmin, let api else { throw SharingError.denied }
        return try await api.call("admin_stats", validSession())
    }

    func adminWalks(before walk: SharingAdminWalk? = nil) async throws -> [SharingAdminWalk] {
        guard isAdmin, let api else { throw SharingError.denied }
        return try await api.call("admin_recent", validSession(),
            ["p_before": walk?.uploadedAt as Any? ?? NSNull(),
             "p_id": walk?.walkId.uuidString as Any? ?? NSNull(), "p_dog": walk?.dogId.uuidString as Any? ?? NSNull()])
    }

    func adminRoute(_ walk: SharingAdminWalk) async throws -> Walk {
        guard isAdmin, let api, let account = state?.account,
              let privateKey = SharingKeychain.read("admin-\(account)") else { throw SharingError.missingKey }
        let rows: [SharingAdminRoute] = try await api.call("admin_route", validSession(), ["p_id": walk.walkId.uuidString, "p_dog": walk.dogId.uuidString])
        guard let row = rows.first else { throw SharingError.denied }
        let key = try SharingCrypto.unwrapForAdmin(row.adminKeyEnvelope, dog: row.dogId, privateKey: privateKey)
        let assignment = WalkSharingAssignment(dog: row.dogId, author: row.author)
        return try SharingCrypto.decrypt(row.ciphertext, id: row.id, assignment: assignment, key: key)
    }

    func loadAdminKey(_ encoded: String) throws {
        guard isAdmin, let api, let account = state?.account,
              let key = Data(base64Encoded: encoded.trimmingCharacters(in: .whitespacesAndNewlines)),
              let privateKey = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: key),
              privateKey.publicKey.rawRepresentation == api.configuration.adminPublicKey else { throw SharingError.missingKey }
        try SharingKeychain.write(key, to: "admin-\(account)")
    }

    func removeAdminKey() {
        guard let account = state?.account else { return }
        SharingKeychain.erase("admin-\(account)")
    }

    private struct PendingDog: Codable {
        let id: UUID
        let key: Data
        let envelope: String
    }

    private func groupKeyName(_ dog: UUID, account: UUID) -> String { "key-\(account)-\(dog)" }
    private func stagedKeyName(_ dog: UUID, account: UUID) -> String { "stage-\(account)-\(dog)" }

    private func storeGroupKey(_ data: Data, dog: UUID, account: UUID) throws {
        let name = groupKeyName(dog, account: account)
        try SharingKeychain.write(data, to: name, sync: true)
    }

    private func groupKey(_ dog: UUID, account: UUID) throws -> Data {
        let hash = groups.first(where: { $0.id == dog })?.keyHash
        let name = groupKeyName(dog, account: account)
        if let key = SharingKeychain.read(name, sync: true),
           SharingCrypto.digest(key.base64EncodedString()) == hash { return key }
        let stage = stagedKeyName(dog, account: account)
        if let key = SharingKeychain.read(stage), SharingCrypto.digest(key.base64EncodedString()) == hash {
            try storeGroupKey(key, dog: dog, account: account)
            SharingKeychain.erase(stage)
            return key
        }
        throw SharingError.missingKey
    }

    private func validSession() async throws -> SharingSession {
        guard let api, let current = session else { throw SharingError.invalidSession }
        if current.expiresAt > Date().timeIntervalSince1970 + 60 { return current }
        if let refresh { return try await refresh.value }
        let task = Task { try await api.refresh(current) }
        refresh = task
        defer { refresh = nil }
        let renewed = try await task.value
        try storeSession(renewed)
        return renewed
    }

    private func storeSession(_ newSession: SharingSession) throws {
        try SharingKeychain.write(JSONEncoder().encode(newSession), to: sessionKey)
        session = newSession
    }

    private func save(_ next: State) throws {
        try journal.saveSharingState(next)
        state = next
    }

    private func operation(invalidInvite: Bool = false, _ work: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer {
            busy = false
            startForegroundPoll()
            kick()
        }
        error = nil
        let pending = syncTask
        pending?.cancel()
        _ = await pending?.value
        do { try await work() }
        catch {
            if invalidInvite { self.error = AppLanguage.text("Nie udało się dołączyć. Sprawdź połączenie lub poproś o nowy kod QR.") }
            else { showSyncError(error, operation: true) }
        }
    }

    private func showSyncError(_ cause: Error? = nil, operation: Bool = false) {
        let message: String
        switch cause as? SharingError {
        case .missingKey: message = AppLanguage.text("Brakuje klucza grupy. Zeskanuj nowy kod z urządzenia opiekuna.")
        case .invalidSession:
            message = AppLanguage.text(isReviewAccount ? "Zaloguj się ponownie do konta demonstracyjnego."
                                        : "Zaloguj się ponownie tym samym kontem Apple.")
        case .denied: message = AppLanguage.text("Operacja wymaga dostępu do tego konta lub grupy.")
        default: message = AppLanguage.text("Synchronizacja spacerów jest niedostępna. Spróbujemy ponownie.")
        }
        if operation { error = message }
        else { syncError = message }
    }

    private func endLease() {
        guard lease != .invalid else { return }
        UIApplication.shared.endBackgroundTask(lease)
        lease = .invalid
    }

    private func clearAccount(removesSyncedKeys: Bool) {
        if let account = state?.account {
            for group in groups {
                if removesSyncedKeys { SharingKeychain.erase(groupKeyName(group.id, account: account), sync: true) }
                SharingKeychain.erase(stagedKeyName(group.id, account: account))
            }
            SharingKeychain.erase("pending-dog-\(account)")
            removeAdminKey()
        }
        SharingKeychain.erase(productionSessionKey)
        SharingKeychain.erase(reviewSessionKey)
        session = nil
        syncError = nil
        state = nil
        launchAuthorized = false
        peers = []
        feed = nil
        decodedDog = nil
        decodedPeers.removeAll()
        isAdmin = false
        lastSync = nil
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshID)
    }
}
