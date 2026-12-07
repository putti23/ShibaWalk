import Foundation

struct Journal {
    private let directory: URL
    private var draftURL: URL { directory.appendingPathComponent("recording.json") }

    private var logURL: URL { directory.appendingPathComponent("events.json") }

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ShibaWalk")
    }

    func recent() throws -> [Walk] {
        try prepare()
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return try files
            .filter { $0.lastPathComponent.hasPrefix("walk-") && $0.pathExtension == "json" }
            .map { try read(Walk.self, from: $0) }
            .sorted { $0.started > $1.started }
    }

    func draft() throws -> Recording? {
        guard FileManager.default.fileExists(atPath: draftURL.path) else { return nil }
        return try read(Recording.self, from: draftURL)
    }

    func save(_ recording: Recording) throws { try write(recording, to: draftURL) }

    func save(_ walk: Walk) throws {
        try write(walk, to: walkURL(walk.id))
    }

    func events() throws -> [ActivityLogEntry] {
        guard FileManager.default.fileExists(atPath: logURL.path) else { return [] }
        return try read([ActivityLogEntry].self, from: logURL)
    }

    func saveEvents(_ entries: [ActivityLogEntry]) throws {
        try write(Array(entries.prefix(100)), to: logURL)
    }

    func removeDraft() throws {
        try remove(at: draftURL)
    }

    func removeWalk(_ id: UUID) throws {
        if (try? draft())?.id == id { try removeDraft() }
        try remove(at: walkURL(id))
    }

    private var accountResetURL: URL { directory.appendingPathComponent("account-reset") }

    var accountResetPending: Bool { FileManager.default.fileExists(atPath: accountResetURL.path) }

    var accountResetRemovesSyncedKeys: Bool { (try? Data(contentsOf: accountResetURL).first) == 1 }

    func beginAccountReset(removesSyncedKeys: Bool = false) throws {
        try prepare()
        try Data([removesSyncedKeys ? 1 : 0]).write(to: accountResetURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func clearLocalAccountData() throws {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for file in files where file.lastPathComponent.hasPrefix("walk-") && file.pathExtension == "json" {
            try remove(at: file)
        }
        try removeDraft()
        try remove(at: logURL)
    }

    func endAccountReset() throws { try remove(at: accountResetURL) }

    private var sharingURL: URL { directory.appendingPathComponent("sharing.json") }
    var hasSharingState: Bool { FileManager.default.fileExists(atPath: sharingURL.path) }

    func loadSharingState<T: Decodable>(_ type: T.Type) throws -> T {
        try read(type, from: sharingURL)
    }

    func saveSharingState<T: Encodable>(_ state: T) throws {
        try write(state, to: sharingURL)
    }

    func clearSharingState() throws {
        try remove(at: sharingURL)
    }

    private var sharingFeedURL: URL { directory.appendingPathComponent("sharing-feed.json") }

    func loadSharingFeed<T: Decodable>(_ type: T.Type) throws -> T {
        try read(type, from: sharingFeedURL)
    }

    func saveSharingFeed<T: Encodable>(_ feed: T) throws {
        try write(feed, to: sharingFeedURL)
    }

    func clearSharingFeed() throws {
        try remove(at: sharingFeedURL)
    }

    private func walkURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("walk-\(id.uuidString).json")
    }

    private func remove(at url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        try prepare()
        try JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
