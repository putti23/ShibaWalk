import BackgroundTasks
import Combine
import CryptoKit
import Foundation
import ImageIO
import UIKit

@MainActor
final class WalkSharing: ObservableObject {
    static let refreshID = "pl.shibawalk.personal.sharing-refresh"
    private static let consentVersion = 2

    private struct Deletion: Codable {
        let id: UUID
        let assignment: WalkSharingAssignment
    }

    private struct FavoriteEdit: Codable, Equatable {
        let saved: Bool
        let route: FavoriteRoute
    }

    private struct LocalDogProfile: Codable {
        let name: String
        let description: String
        let photo: Data?
    }

    private struct State: Codable {
        let account: UUID
        var name: String
        var enabled = false
        var selectedDog: UUID?
        var automaticDog: UUID?
        var localDogProfiles: [UUID: LocalDogProfile]?
        var dogAvatars: [UUID: Data]?
        var avatarChecked: [UUID: Date]?
        var favoriteEdits: [UUID: FavoriteEdit]?
        var favoriteCache: [FavoriteRoute]?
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
        let head: Int64?
        let older: HistoryCursor?
        let rows: [SharingRow]
    }

    private struct DogFeedPage: Decodable {
        let dog: UUID
        let page: FeedPage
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
    @Published private(set) var favoriteChanges = 0
    @Published private(set) var isAdmin = false
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var syncError: String?
    @Published private(set) var lastSync: Date?
    @Published private(set) var uploadingWalks: Set<UUID> = []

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
    private var feeds: [UUID: Feed] = [:]
    private var cachedRows: [Walk.HistoryID: SharingRow] = [:]
    private var decodedPeers: [Walk.HistoryID: (revision: Int64, walk: Walk)] = [:]
    private var lease = UIBackgroundTaskIdentifier.invalid
    private var foregroundPoll: Task<Void, Never>?
    private var active = false

    var hasOlderGroupWalks: Bool { feeds.values.contains { $0.older != nil } }
    var accountResetPending: Bool { journal.accountResetPending }
    var available: Bool { api != nil }
    var appleSignInAvailable: Bool { productionAPI != nil && !isReviewAccount }
    var reviewSignInAvailable: Bool { reviewAPI != nil && (state == nil || isReviewAccount) }
    var isReviewAccount: Bool { state?.reviewProjectHost != nil }
    var enabled: Bool { !journal.accountResetPending && state?.enabled == true && api != nil }
    var name: String { state?.name ?? "" }
    var groups: [SharingGroup] { state?.groups ?? [] }
    var defaultDog: UUID? { groups.first { $0.personal && $0.primaryProfile != false && $0.archived != true }?.id }
    var selectableDogs: [SharingGroup] { groups.filter { $0.archived != true && ($0.personal || enabled) } }
    var supportsMultipleDogProfiles: Bool { groups.contains { $0.primaryProfile != nil } }
    var selectedDog: UUID? {
        selectableDogs.first { $0.id == state?.selectedDog }?.id ?? defaultDog
    }
    var autoStartDog: UUID? {
        guard let id = state?.automaticDog else { return defaultDog }
        return selectableDogs.first { $0.id == id }?.id
    }
    var hasAutoStartDog: Bool { state?.automaticDog == nil || autoStartDog != nil }
    var onAutoDogChange: (() -> Void)?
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
        reviewAPI = production?.reviewConfiguration().map(SharingAPI.init)
        let stored = try? journal.loadSharingState(State.self)
        state = stored
        let savedSession = SharingKeychain.read(sessionKey).flatMap { try? JSONDecoder().decode(SharingSession.self, from: $0) }
        if let stored, stored.account == savedSession?.user.id { session = savedSession }
        canResetLocalAccount = journal.accountResetPending || (isReviewAccount && api == nil)
        restoreFeed()
    }

    func assignment(for id: UUID? = nil) -> WalkSharingAssignment? {
        guard enabled, let account = state?.account, let dog = id ?? selectedDog,
              selectableDogs.contains(where: { $0.id == dog }) else { return nil }
        return WalkSharingAssignment(dog: dog, author: account)
    }

    func dogName(for walk: Walk) -> String {
        dogName(walk.dogProfileID ?? walk.sharingAssignment?.dog)
    }

    func dogName(_ id: UUID?) -> String {
        guard let id = id ?? defaultDog else { return AppLanguage.text("Mój pies") }
        guard let group = groups.first(where: { $0.id == id }) else { return AppLanguage.text("Udostępniony pies") }
        return state?.localDogProfiles?[id]?.name ?? group.label
    }

    func chooseAutoStartDog(_ id: UUID?) {
        guard var next = state, let id, selectableDogs.contains(where: { $0.id == id }) else { return }
        next.automaticDog = id
        do {
            try save(next)
            onAutoDogChange?()
        } catch { showSyncError() }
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
        return cachedRows[walk.historyID] != nil || (assignment.author == state?.account && state?.uploaded.contains(walk.id) == true)
    }

    func isDuplicate(_ walk: Walk) -> Bool { cachedRows[walk.historyID]?.duplicate == true }

    func caregiver(for walk: Walk) -> String {
        if isOwn(walk) { return AppLanguage.text("Ty") }
        return cachedRows[walk.historyID]?.displayName ?? AppLanguage.text("Opiekun")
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
            if reviewAPI != nil {
                let isReview: Bool = try await productionAPI.call("is_review", credentials)
                guard !isReview else { throw SharingError.denied }
            }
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
            let isReview: Bool = try await reviewAPI.call("is_review", credentials)
            guard isReview else {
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
            try await api.change("profile", newSession, ["p_name": name, "p_consent_version": Self.consentVersion])
            let updated = try await groupsWithDefault(api, newSession)
            guard var next = state, next.account == account else { throw SharingError.invalidSession }
            next.name = name
            next.groups = updated
            next.selectedDog = next.groups.first(where: { $0.id == next.selectedDog })?.id
                ?? next.groups.first(where: { $0.personal && $0.primaryProfile != false })?.id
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
            try replaceFeeds([:])
            onAutoDogChange?()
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
        guard !busy, var next = state, id != selectedDog, selectableDogs.contains(where: { $0.id == id }) else { return }
        next.selectedDog = id
        do { try save(next) }
        catch { showSyncError() }
    }

    func invite(for dog: UUID? = nil) async -> String? {
        var result: String?
        await operation {
            guard let api, let assignment = assignment(for: dog),
                  groups.contains(where: { $0.id == assignment.dog && $0.personal }) else { throw SharingError.unavailable }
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
            guard let api, let current = state, enabled else { throw SharingError.unavailable }
            let invite = try SharingInvite(code: code)
            guard invite.belongs(toReviewProject: current.reviewProjectHost) else { throw SharingError.invalidInvite }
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
            let snapshot: SyncState = try await api.call("sync_state", credentials)
            guard snapshot.groups.contains(where: {
                $0.id == invite.dog && $0.keyHash == SharingCrypto.digest(invite.key.base64EncodedString())
            }) else {
                SharingKeychain.erase(stage)
                throw SharingError.invalidInvite
            }
            try storeGroupKey(invite.key, dog: invite.dog, account: credentials.user.id)
            SharingKeychain.erase(stage)
            try applyGroups(snapshot.groups)
            guard var next = state, next.account == current.account else { throw SharingError.invalidSession }
            next.selectedDog = invite.dog
            try save(next)
        }
    }

    private func allocateDog(_ api: SharingAPI, pendingKey: String) throws -> PendingDog {
        if let data = SharingKeychain.read(pendingKey), let existing = try? JSONDecoder().decode(PendingDog.self, from: data) {
            return existing
        }
        let dog = UUID()
        let key = SharingCrypto.randomBytes()
        let pending = PendingDog(id: dog, key: key,
                                 envelope: try SharingCrypto.wrapForAdmin(key, dog: dog, publicKey: api.configuration.adminPublicKey))
        try SharingKeychain.write(JSONEncoder().encode(pending), to: pendingKey)
        return pending
    }

    private func dogCredentials(_ pending: PendingDog) -> [String: Any] {
        ["p_id": pending.id.uuidString, "p_admin_key": pending.envelope,
         "p_key_hash": SharingCrypto.digest(pending.key.base64EncodedString())]
    }

    private func groupsWithDefault(_ api: SharingAPI, _ session: SharingSession,
                                   known: [SharingGroup]? = nil) async throws -> [SharingGroup] {
        let groups: [SharingGroup]
        if let known { groups = known }
        else {
            let snapshot: SyncState = try await api.call("sync_state", session)
            groups = snapshot.groups
        }
        let pendingKey = "pending-dog-\(session.user.id)"
        if groups.contains(where: { $0.personal && $0.primaryProfile != false }) {
            SharingKeychain.erase(pendingKey)
            return groups
        }
        let pending = try allocateDog(api, pendingKey: pendingKey)
        try storeGroupKey(pending.key, dog: pending.id, account: session.user.id)
        do {
            try await api.change("create_dog", session, dogCredentials(pending))
        } catch {
            let recovered: SyncState = try await api.call("sync_state", session)
            guard recovered.groups.contains(where: { $0.personal && $0.primaryProfile != false }) else { throw error }
            SharingKeychain.erase(pendingKey)
            return recovered.groups
        }
        let updated: SyncState = try await api.call("sync_state", session)
        SharingKeychain.erase(pendingKey)
        return updated.groups
    }

    func dogAvatar(_ id: UUID?) -> Data? {
        guard let id = id ?? defaultDog else { return nil }
        return state?.dogAvatars?[id] ?? state?.localDogProfiles?[id]?.photo
    }

    // Reject oversized sources before decoding. Photos generated by the app are at most 1280 px.
    private nonisolated static func avatarSource(_ photo: Data) -> CGImageSource? {
        guard photo.count <= 1_000_000,
              let source = CGImageSourceCreateWithData(photo as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int,
              let h = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...2048).contains(w), (1...2048).contains(h) else { return nil }
        return source
    }

    private nonisolated static func thumbnail(_ photo: Data?) -> Data? {
        guard let photo, let source = avatarSource(photo) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 120
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image).jpegData(compressionQuality: 0.75)
    }

    private func cacheDogAvatar(_ thumbnail: Data?, for id: UUID, in next: inout State) {
        if next.dogAvatars == nil { next.dogAvatars = [:] }
        if next.avatarChecked == nil { next.avatarChecked = [:] }
        next.dogAvatars?[id] = thumbnail
        next.avatarChecked?[id] = Date()
    }

    func loadDogAvatars(_ visible: [UUID]) async {
        struct Avatar: Decodable, Sendable {
            let id: UUID
            let photo: Data?
        }
        guard let api, let account = state?.account, supportsMultipleDogProfiles else { return }
        let now = Date()
        let ids = visible.prefix(3).filter { id in
            guard selectableDogs.contains(where: { $0.id == id }) else { return false }
            guard let checked = state?.avatarChecked?[id] else { return true }
            return !(0..<86400).contains(now.timeIntervalSince(checked))
        }
        guard !ids.isEmpty else { return }
        do {
            let credentials = try await validSession()
            try Task.checkCancellation()
            guard credentials.user.id == account else { return }
            let avatars: [Avatar] = try await api.call("dog_avatars", credentials, ["p_ids": ids.map(\.uuidString)])
            let thumbnails = await Task.detached(priority: .utility) {
                avatars.prefix(3).map { ($0.id, Self.thumbnail($0.photo)) }
            }.value
            try Task.checkCancellation()
            guard var next = state, next.account == account else { return }
            for (id, thumbnail) in thumbnails where ids.contains(id)
                && selectableDogs.contains(where: { $0.id == id })
                && (next.avatarChecked?[id] ?? .distantPast) < now {
                cacheDogAvatar(thumbnail, for: id, in: &next)
            }
            if next.avatarChecked != state?.avatarChecked { try save(next) }
        } catch { }
    }

    func canArchiveDog(_ dog: SharingGroup) -> Bool {
        dog.personal && dog.archived == false && selectableDogs.filter { $0.personal }.count > 1
    }

    func archiveDog(_ id: UUID) async -> Bool {
        guard !busy, let dog = selectableDogs.first(where: { $0.id == id }), canArchiveDog(dog) else { return false }
        var removed = false
        await operation {
            guard let api else { throw SharingError.unavailable }
            let credentials = try await validSession()
            try await api.change("dog_archive", credentials, ["p_id": id.uuidString])
            let updated: SyncState = try await api.call("sync_state", credentials)
            try applyGroups(updated.groups)
            removed = true
        }
        return removed
    }

    func dogProfile(_ id: UUID) async throws -> DogProfile {
        guard let api, let dog = selectableDogs.first(where: { $0.id == id }) else { throw SharingError.unavailable }
        if !supportsMultipleDogProfiles {
            let local = dog.personal ? state?.localDogProfiles?[id] : nil
            return DogProfile(name: local?.name ?? dog.label, description: local?.description ?? "",
                              photo: local?.photo, caregivers: [])
        }
        let profile: DogProfile = try await api.call("dog_profile", validSession(), ["p_id": id.uuidString])
        if let photo = profile.photo, Self.avatarSource(photo) == nil {
            throw SharingError.server
        }
        if let local = state?.localDogProfiles?[id], profile.name == nil {
            return DogProfile(name: local.name, description: local.description, photo: local.photo, caregivers: profile.caregivers)
        }
        if var next = state, next.groups.contains(where: { $0.id == id }) {
            cacheDogAvatar(Self.thumbnail(profile.photo), for: id, in: &next)
            if next.dogAvatars != state?.dogAvatars { try? save(next) }
        }
        return profile
    }

    func saveDog(_ dog: UUID?, profileName: String, description: String, photo: Data?) async -> Bool {
        guard !busy else { return false }
        let trimmedName = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...35).contains(trimmedName.count), description.count <= 160 else { return false }
        if !supportsMultipleDogProfiles {
            guard var next = state, let dog, selectableDogs.contains(where: { $0.id == dog && $0.personal }) else { return false }
            var profiles = next.localDogProfiles ?? [:]
            profiles[dog] = LocalDogProfile(name: trimmedName, description: description, photo: photo)
            next.localDogProfiles = profiles
            do { try save(next); return true }
            catch { showSyncError(error, operation: true); return false }
        }
        var saved = false
        await operation {
            guard let api else { throw SharingError.unavailable }
            let credentials = try await validSession()
            var fields: [String: Any] = ["p_name": trimmedName, "p_description": description,
                                          "p_photo": photo?.base64EncodedString() as Any? ?? NSNull()]
            let savedID: UUID
            if let dog {
                savedID = dog
                fields["p_id"] = dog.uuidString
                try await api.change("dog_update", credentials, fields)
            } else {
                let pendingKey = "pending-add-dog-\(credentials.user.id)"
                let allocation = try allocateDog(api, pendingKey: pendingKey)
                savedID = allocation.id
                try storeGroupKey(allocation.key, dog: allocation.id, account: credentials.user.id)
                fields.merge(dogCredentials(allocation)) { _, new in new }
                try await api.change("dog_add", credentials, fields)
            }
            let updated: SyncState = try await api.call("sync_state", credentials)
            try applyGroups(updated.groups)
            if var next = state {
                next.localDogProfiles?.removeValue(forKey: savedID)
                cacheDogAvatar(Self.thumbnail(photo), for: savedID, in: &next)
                if dog == nil { next.selectedDog = savedID }
                try save(next)
            }
            if dog == nil { SharingKeychain.erase("pending-add-dog-\(credentials.user.id)") }
            saved = true
        }
        return saved
    }

    func removeCaregiver(_ caregiver: UUID, from dog: UUID) async -> Bool {
        guard !busy else { return false }
        var removed = false
        await operation {
            guard let api else { throw SharingError.unavailable }
            let credentials = try await validSession()
            try await api.change("dog_remove_caregiver", credentials, ["p_id": dog.uuidString, "p_user": caregiver.uuidString])
            removed = true
        }
        return removed
    }

    func markForDeletion(_ walk: Walk) throws {
        guard let assignment = walk.sharingAssignment else { return }
        guard var next = state, assignment.author == next.account else { throw SharingError.denied }
        next.deletions[walk.id] = Deletion(id: walk.id, assignment: assignment)
        try save(next)
        peers.removeAll { $0.historyID == walk.historyID }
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
        guard !journal.accountResetPending, launchAuthorized,
              enabled || defaultDog == nil || hasFavoriteEdits || state?.deletions.isEmpty == false else { return }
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
        guard !journal.accountResetPending, !busy, enabled || hasFavoriteEdits || state?.deletions.isEmpty == false else {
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
        guard !journal.accountResetPending, api != nil, enabled || hasFavoriteEdits || state?.deletions.isEmpty == false else { return }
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
                        isAdmin = false
                        removeCachedFeeds()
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
        do { try await pushFavorites(api, credentials) }
        catch SharingError.unsupported {
            // Keep the local favorites queue until this project supports it.
        }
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
            if var current = feeds[deletion.assignment.dog], current.rows.removeValue(forKey: deletion.id) != nil {
                var nextFeeds = feeds
                nextFeeds[current.dog] = current
                try replaceFeeds(nextFeeds)
            }
            if var current = state {
                current.deletions.removeValue(forKey: deletion.id)
                current.uploaded.remove(deletion.id)
                try save(current)
            }
        }
        let currentGroups = try await groupsWithDefault(api, credentials, known: syncState.groups)
        try Task.checkCancellation()
        try applyGroups(currentGroups)
        guard enabled else { return }
        let personalDogs = Set(groups.filter(\.personal).map(\.id))
        let historyCutoff = state?.acceptedTermsVersion == Self.consentVersion ? state?.historyCutoff : nil
        var local = try readLocalWalks()
        var uploadFailed = false
        var uploadRecords: [[String: Any]] = []
        var uploadIDs: Set<UUID> = []
        var hasMoreUploads = false
        var uploadBytes = 0
        for index in local.indices {
            try Task.checkCancellation()
            guard enabled, !pendingDelete(local[index].id), state?.uploaded.contains(local[index].id) != true else { continue }
            do {
                if local[index].sharingAssignment == nil, let historyCutoff, local[index].started <= historyCutoff,
                   let dog = local[index].dogProfileID ?? defaultDog, personalDogs.contains(dog) {
                    // Confirm the private group's key before assigning a local walk to it.
                    _ = try groupKey(dog, account: account)
                    let assignment = WalkSharingAssignment(dog: dog, author: account, historical: true)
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
                uploadIDs.insert(walk.id)
                uploadBytes += bytes
            } catch is CancellationError { throw CancellationError() }
            catch { uploadFailed = true }
        }
        if !uploadRecords.isEmpty {
            uploadingWalks = uploadIDs
            defer { uploadingWalks.removeAll() }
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
        let requested = groups.filter { group in
            guard (try? groupKey(group.id, account: account)) != nil else { return false }
            guard let feed = feeds[group.id], feed.hasActivityHistory == true else { return true }
            return group.revision.map { $0 > feed.revision } ?? true
        }
        let localByID = Dictionary(uniqueKeysWithValues: local.map { ($0.id, $0) })
        var remaining = ArraySlice(requested)
        while !remaining.isEmpty {
            let requests = remaining.prefix(4).map { group in
                var args: [String: Any] = ["dog": group.id.uuidString]
                if let feed = feeds[group.id], feed.hasActivityHistory == true { args["after"] = feed.revision }
                return args
            }
            let pages = try await fetchDogFeeds(requests, api: api, session: credentials)
            try Task.checkCancellation()
            guard enabled, state?.account == account, !pages.isEmpty else { return }
            var nextFeeds = feeds
            for result in pages {
                let dog = result.dog
                var current = nextFeeds[dog] ?? Feed(account: account, dog: dog)
                if let head = result.page.head {
                    current.revision = head
                    current.hasActivityHistory = true
                    current.older = result.page.older
                }
                for row in result.page.rows {
                    if row.deleted || row.hidden == true {
                        current.rows.removeValue(forKey: row.id)
                        if row.deleted && localByID[row.id]?.sharingAssignment?.dog == dog {
                            try onLocalRemoval?(row.id)
                            if var next = state, next.uploaded.remove(row.id) != nil { try save(next) }
                        }
                    } else if (current.rows[row.id]?.revision ?? -1) < row.revision {
                        current.rows[row.id] = row
                    }
                    current.revision = max(current.revision, row.revision)
                }
                nextFeeds[dog] = current
            }
            if try replaceFeeds(nextFeeds) { uploadFailed = true }
            remaining = remaining.dropFirst(pages.count)
        }
        if uploadFailed { showSyncError() }
        else { syncError = nil }
    }

    func loadOlderGroupWalks() async {
        guard enabled, let api, hasOlderGroupWalks else { return }
        await operation {
            let credentials = try await validSession()
            let olderFeeds = feeds.values.filter { $0.older != nil }.sorted {
                let left = $0.older
                let right = $1.older
                let leftDate = left.flatMap { Self.historyDate($0.time) } ?? .distantPast
                let rightDate = right.flatMap { Self.historyDate($0.time) } ?? .distantPast
                if leftDate == rightDate { return $0.dog.uuidString < $1.dog.uuidString }
                return leftDate > rightDate
            }.prefix(4)
            let requests = olderFeeds.compactMap { feed -> [String: Any]? in
                guard let cursor = feed.older else { return nil }
                return ["dog": feed.dog.uuidString, "before_time": cursor.time, "before_id": cursor.id.uuidString]
            }
            guard !requests.isEmpty else { return }
            let pages = try await fetchDogFeeds(requests, api: api, session: credentials)
            var nextFeeds = feeds
            for result in pages {
                guard var current = nextFeeds[result.dog] else { continue }
                for row in result.page.rows where (current.rows[row.id]?.revision ?? -1) < row.revision {
                    current.rows[row.id] = row
                }
                current.older = result.page.older
                nextFeeds[result.dog] = current
            }
            if try replaceFeeds(nextFeeds) { showSyncError() }
        }
    }

    private func fetchDogFeeds(_ requests: [[String: Any]], api: SharingAPI, session: SharingSession) async throws -> [DogFeedPage] {
        if supportsMultipleDogProfiles {
            return try await api.call("dog_feeds", session, ["p_requests": requests])
        }
        // Keep the existing per-dog history available on a server with the 1.7 API.
        var pages: [DogFeedPage] = []
        for request in requests {
            try Task.checkCancellation()
            guard let dog = request["dog"] as? String, let id = UUID(uuidString: dog) else { continue }
            var args: [String: Any] = ["p_dog": dog]
            let page: FeedPage
            if let revision = request["after"] {
                args["p_after"] = revision
                let rows: [SharingRow] = try await api.call("walks", session, args)
                page = FeedPage(head: nil, older: nil, rows: rows)
            } else {
                args["p_before_time"] = request["before_time"]
                args["p_before_id"] = request["before_id"]
                page = try await api.call("walks_history", session, args)
            }
            pages.append(DogFeedPage(dog: id, page: page))
        }
        return pages
    }

    private static func historyDate(_ value: String) -> Date? {
        (try? Date(value, strategy: .iso8601.time(includingFractionalSeconds: true))) ??
            (try? Date(value, strategy: .iso8601))
    }

    private func applyGroups(_ updated: [SharingGroup]) throws {
        guard var next = state else { return }
        let previousAutoDog = autoStartDog
        let ids = Set(updated.map(\.id))
        let revoked = next.groups.filter { !ids.contains($0.id) }
        let remainingFeeds = feeds.filter { ids.contains($0.key) }
        if remainingFeeds.count != feeds.count {
            do { try replaceFeeds(remainingFeeds) }
            catch { removeCachedFeeds() }
        }
        guard next.groups != updated else { return }
        for group in revoked {
            SharingKeychain.erase(groupKeyName(group.id, account: next.account), sync: true)
            SharingKeychain.erase(stagedKeyName(group.id, account: next.account))
            next.dogAvatars?.removeValue(forKey: group.id)
            next.avatarChecked?.removeValue(forKey: group.id)
        }
        next.groups = updated
        if let selection = next.selectedDog, !updated.contains(where: { $0.id == selection && $0.archived != true }) {
            next.selectedDog = nil
        }
        if let automatic = next.automaticDog, updated.contains(where: { $0.id == automatic && $0.archived == true }) {
            next.automaticDog = nil
        }
        try save(next)
        if previousAutoDog != autoStartDog { onAutoDogChange?() }
    }

    private func restoreFeed() {
        guard enabled, let account = state?.account else { return }
        var stored = (try? journal.loadSharingFeed([UUID: Feed].self)) ?? [:]
        if stored.isEmpty, let old = try? journal.loadSharingFeed(Feed.self) { stored[old.dog] = old }
        let ids = Set(groups.map(\.id))
        feeds = stored.filter { ids.contains($0.key) && $0.value.account == account && $0.key == $0.value.dog }
        if rebuildPeers() { showSyncError() }
    }

    @discardableResult
    private func replaceFeeds(_ next: [UUID: Feed]) throws -> Bool {
        if next.isEmpty { try journal.clearSharingFeed() }
        else { try journal.saveSharingFeed(next) }
        feeds = next
        return rebuildPeers()
    }

    private func removeCachedFeeds() {
        feeds = [:]
        cachedRows = [:]
        decodedPeers = [:]
        peers = []
        try? journal.clearSharingFeed()
    }

    private func readLocalWalks() throws -> [Walk] {
        if let localJournal { return localJournal() }
        return try journal.recent()
    }

    private func rebuildPeers() -> Bool {
        let localIDs = Set(((try? readLocalWalks()) ?? []).map(\.historyID))
        var downloaded: [Walk.HistoryID: (revision: Int64, walk: Walk)] = [:]
        var rows: [Walk.HistoryID: SharingRow] = [:]
        var failed = false
        for feed in feeds.values {
            guard let key = try? groupKey(feed.dog, account: feed.account) else {
                failed = true
                continue
            }
            for row in feed.rows.values {
                guard let ciphertext = row.ciphertext, let assignment = row.assignment else { continue }
                let identity = Walk.HistoryID(walk: row.id, dog: assignment.dog, author: assignment.author)
                rows[identity] = row
                guard !localIDs.contains(identity), state?.deletions[row.id]?.assignment != assignment else { continue }
                if let existing = decodedPeers[identity], existing.revision == row.revision {
                    downloaded[identity] = existing
                    continue
                }
                do {
                    let walk = try SharingCrypto.decrypt(ciphertext, id: row.id, assignment: assignment, key: key)
                    downloaded[identity] = (row.revision, walk)
                } catch { failed = true }
            }
        }
        cachedRows = rows
        decodedPeers = downloaded
        peers = downloaded.values.map(\.walk)
        return failed
    }

    func discover<T: Decodable>(_ name: String, _ args: [String: Any] = [:]) async throws -> T {
        guard let api else { throw SharingError.unavailable }
        return try await api.discover(name, validSession(), args)
    }

    func changeDiscovery(_ name: String, _ args: [String: Any]) async throws {
        guard let api else { throw SharingError.unavailable }
        try await api.changeDiscovery(name, validSession(), args)
    }

    private var hasFavoriteEdits: Bool { state?.favoriteEdits?.isEmpty == false }

    func favoriteStatus(_ id: UUID) async throws -> Bool {
        if let edit = state?.favoriteEdits?[id] { return edit.saved }
        do { return try await discover("favorite_status", ["p_id": id.uuidString]) }
        catch is CancellationError { throw CancellationError() }
        catch SharingError.invalidSession { throw SharingError.invalidSession }
        catch { return state?.favoriteCache?.contains { $0.id == id } ?? false }
    }

    func setFavorite(_ detail: PublicWalkDetail, saved: Bool) throws {
        guard var next = state, launchAuthorized, detail.status == .published else { throw SharingError.unavailable }
        let route = FavoriteRoute(id: detail.id, authorId: detail.authorId, title: detail.title, distanceMeters: detail.distanceMeters)
        var edits = next.favoriteEdits ?? [:]
        edits[detail.id] = FavoriteEdit(saved: saved, route: route)
        next.favoriteEdits = edits
        try save(next)
        favoriteChanges += 1
        kick()
    }

    private func pushFavorites(_ api: SharingAPI, _ session: SharingSession) async throws {
        guard let edits = state?.favoriteEdits, !edits.isEmpty else { return }
        let batch = edits.sorted { $0.key.uuidString < $1.key.uuidString }.prefix(20)
        let records = batch.map { ["id": $0.key.uuidString, "saved": $0.value.saved] as [String: Any] }
        try await api.changeDiscovery("favorite_apply", session, ["p_records": records])
        try Task.checkCancellation()
        guard var next = state, next.account == session.user.id else { return }
        var cached = Dictionary(uniqueKeysWithValues: (next.favoriteCache ?? []).map { ($0.id, $0) })
        for (id, edit) in batch where next.favoriteEdits?[id] == edit {
            next.favoriteEdits?.removeValue(forKey: id)
            cached[id] = edit.saved ? edit.route : nil
        }
        next.favoriteCache = Array(cached.values.sorted { $0.id.uuidString < $1.id.uuidString }.prefix(80))
        try save(next)
        if hasFavoriteEdits { followUp = true }
    }

    func favorites(after cursor: UUID?, blocked: [UUID]) async throws -> (routes: [FavoriteRoute], next: UUID?) {
        guard let account = state?.account else { throw SharingError.invalidSession }
        var parameters: [String: Any] = ["p_blocked": blocked.map(\.uuidString)]
        if let cursor { parameters["p_after"] = cursor.uuidString }
        let page: [FavoriteRoute]
        let nextCursor: UUID?
        do {
            page = try await discover("favorites", parameters)
            nextCursor = page.count == 20 ? page.last?.id : nil
            try Task.checkCancellation()
            guard var next = state, next.account == account else { throw CancellationError() }
            if cursor == nil {
                next.favoriteCache = page
                try save(next)
            }
        } catch is CancellationError { throw CancellationError() }
        catch SharingError.invalidSession { throw SharingError.invalidSession }
        catch {
            guard cursor == nil, state?.account == account else { throw error }
            return (applyFavoriteEdits(state?.favoriteCache ?? [], blocked: blocked, lower: nil, upper: nil), nil)
        }
        return (applyFavoriteEdits(page, blocked: blocked, lower: cursor, upper: nextCursor), nextCursor)
    }

    private func applyFavoriteEdits(_ routes: [FavoriteRoute], blocked: [UUID], lower: UUID?, upper: UUID?) -> [FavoriteRoute] {
        let blockSet = Set(blocked)
        var items = Dictionary(uniqueKeysWithValues: routes.filter { !blockSet.contains($0.authorId) }.map { ($0.id, $0) })
        for (id, edit) in state?.favoriteEdits ?? [:] where !blockSet.contains(edit.route.authorId) {
            if let lower, id.uuidString <= lower.uuidString { continue }
            if let upper, id.uuidString > upper.uuidString { continue }
            items[id] = edit.saved ? edit.route : nil
        }
        return items.values.sorted { $0.id.uuidString < $1.id.uuidString }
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
            SharingKeychain.erase("pending-add-dog-\(account)")
            removeAdminKey()
        }
        SharingKeychain.erase(productionSessionKey)
        SharingKeychain.erase(reviewSessionKey)
        session = nil
        syncError = nil
        state = nil
        launchAuthorized = false
        removeCachedFeeds()
        isAdmin = false
        lastSync = nil
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshID)
    }
}
