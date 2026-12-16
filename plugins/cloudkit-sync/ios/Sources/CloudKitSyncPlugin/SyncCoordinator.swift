import Foundation
import CloudKit

/// Two-way sync between Clearday's items and the user's private iCloud database, using CKSyncEngine.
///
/// Every Clearday item (to-do, list, section, settings) is one CKRecord of type "Item" in the
/// private zone "Clearday", named by the item's id, with two fields:
///   json  String  the whole item as JSON, exactly as the web app stores it
///   mod   Double  last-modified time in milliseconds, used for last-writer-wins merging
///
/// CKSyncEngine schedules fetches and sends, retries transient errors, survives restarts through
/// its serialized state, and listens for push notifications when the app has registered for them.
@available(iOS 17.0, *)
final class SyncCoordinator: CKSyncEngineDelegate, @unchecked Sendable {
    struct Item: Codable {
        var id: String
        var json: String
        var mod: Double
        /// The record's CloudKit system fields (change tag etc.), so saves update rather than conflict.
        var system: Data?
    }

    typealias Emit = (String, [String: Any]) -> Void

    static let zoneID = CKRecordZone.ID(zoneName: "Clearday", ownerName: CKCurrentUserDefaultName)
    static let recordType = "Item"

    private let container: CKContainer
    private let emit: Emit
    private let lock = NSLock()
    private let io = DispatchQueue(label: "clearday.cloudkit.store")
    private var store: [String: Item] = [:]
    private var engine: CKSyncEngine!

    private static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CloudKitSync", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }
    private static var storeURL: URL { directory.appendingPathComponent("store.json") }
    private static var stateURL: URL { directory.appendingPathComponent("state.json") }

    static func deleteLocalState() {
        try? FileManager.default.removeItem(at: storeURL)
        try? FileManager.default.removeItem(at: stateURL)
    }

    init(containerIdentifier: String, emit: @escaping Emit) {
        container = CKContainer(identifier: containerIdentifier)
        self.emit = emit
        if let data = try? Data(contentsOf: Self.storeURL),
           let saved = try? JSONDecoder().decode([String: Item].self, from: data) {
            store = saved
        }
        let state = (try? Data(contentsOf: Self.stateURL))
            .flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
        var configuration = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: state,
            delegate: self
        )
        configuration.automaticallySync = true
        engine = CKSyncEngine(configuration)
        if state == nil {
            // First run on this device: make sure our zone exists.
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        }
    }

    // MARK: - Called from the plugin

    func saveLocal(_ items: [Item]) {
        guard !items.isEmpty else { return }
        lock.lock()
        for var item in items {
            item.system = store[item.id]?.system
            store[item.id] = item
        }
        lock.unlock()
        persist()
        engine.state.add(pendingRecordZoneChanges: items.map { .saveRecord(Self.recordID($0.id)) })
    }

    func removeLocal(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        lock.lock()
        for id in ids { store[id] = nil }
        lock.unlock()
        persist()
        engine.state.add(pendingRecordZoneChanges: ids.map { .deleteRecord(Self.recordID($0)) })
    }

    func syncNow() async throws {
        try await engine.fetchChanges()
        try await engine.sendChanges()
    }

    func fetchSoon() {
        Task { try? await self.engine.fetchChanges() }
    }

    // MARK: - CKSyncEngineDelegate

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case .stateUpdate(let update):
            if let data = try? JSONEncoder().encode(update.stateSerialization) {
                try? data.write(to: Self.stateURL, options: .atomic)
            }

        case .accountChange(let change):
            switch change.changeType {
            case .signIn:
                emit("status", ["state": "available", "message": "Signed in to iCloud."])
                fetchSoon()
            case .signOut, .switchAccounts:
                // The data in iCloud belongs to that account; keep the user's to-dos on the device
                // but forget what we knew about the old account's records.
                lock.lock(); store = [:]; lock.unlock()
                persist()
                emit("status", ["state": "noAccount", "message": "iCloud account changed. Your to-dos stay on this device."])
                emit("zoneDeleted", [:])
            @unknown default:
                break
            }

        case .fetchedDatabaseChanges(let changes):
            for deletion in changes.deletions where deletion.zoneID == Self.zoneID {
                lock.lock(); store = [:]; lock.unlock()
                persist()
                emit("zoneDeleted", [:])
            }

        case .fetchedRecordZoneChanges(let changes):
            var upserts: [[String: Any]] = []
            var deletions: [String] = []
            lock.lock()
            for modification in changes.modifications {
                let record = modification.record
                guard record.recordType == Self.recordType, let json = record["json"] as? String else { continue }
                let id = record.recordID.recordName
                let mod = (record["mod"] as? Double) ?? 0
                store[id] = Item(id: id, json: json, mod: mod, system: Self.encodeSystemFields(record))
                upserts.append(["id": id, "json": json, "mod": mod])
            }
            for deletion in changes.deletions {
                let id = deletion.recordID.recordName
                store[id] = nil
                deletions.append(id)
            }
            lock.unlock()
            persist()
            if !upserts.isEmpty || !deletions.isEmpty {
                emit("changes", ["upserts": upserts, "deletions": deletions])
            }

        case .sentRecordZoneChanges(let sent):
            var retry: [CKSyncEngine.PendingRecordZoneChange] = []
            var upserts: [[String: Any]] = []
            var needsZone = false
            var message: String?
            lock.lock()
            for record in sent.savedRecords {
                let id = record.recordID.recordName
                store[id]?.system = Self.encodeSystemFields(record)
            }
            for failure in sent.failedRecordSaves {
                let recordID = failure.record.recordID
                let id = recordID.recordName
                switch failure.error.code {
                case .serverRecordChanged:
                    // Another device saved first. Newest edit wins.
                    guard let server = failure.error.serverRecord else { continue }
                    let serverMod = (server["mod"] as? Double) ?? 0
                    if let local = store[id], local.mod > serverMod {
                        store[id]?.system = Self.encodeSystemFields(server)
                        retry.append(.saveRecord(recordID))
                    } else if let json = server["json"] as? String {
                        store[id] = Item(id: id, json: json, mod: serverMod, system: Self.encodeSystemFields(server))
                        upserts.append(["id": id, "json": json, "mod": serverMod])
                    }
                case .zoneNotFound:
                    needsZone = true
                    store[id]?.system = nil
                    retry.append(.saveRecord(recordID))
                case .unknownItem:
                    // The record was deleted on the server; save it again as new.
                    store[id]?.system = nil
                    retry.append(.saveRecord(recordID))
                case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable,
                     .notAuthenticated, .operationCancelled, .requestRateLimited:
                    break // CKSyncEngine retries these on its own.
                default:
                    message = failure.error.localizedDescription
                }
            }
            lock.unlock()
            persist()
            if needsZone {
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
            }
            if !retry.isEmpty { syncEngine.state.add(pendingRecordZoneChanges: retry) }
            if !upserts.isEmpty { emit("changes", ["upserts": upserts, "deletions": [String]()]) }
            if let message { emit("status", ["state": "error", "message": message]) }

        case .willFetchChanges, .willSendChanges:
            emit("status", ["state": "syncing", "message": "Syncing with iCloud…"])

        case .didFetchChanges, .didSendChanges:
            emit("status", ["state": "idle", "message": "Up to date with iCloud."])

        default:
            break
        }
    }

    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let scope = context.options.scope
        let changes = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { recordID in
            self.record(for: recordID)
        }
    }

    // MARK: - Records

    private static func recordID(_ id: String) -> CKRecord.ID {
        CKRecord.ID(recordName: id, zoneID: zoneID)
    }

    /// Builds the record to upload. Returning nil drops the pending change (the item is gone).
    private func record(for recordID: CKRecord.ID) -> CKRecord? {
        lock.lock()
        let item = store[recordID.recordName]
        lock.unlock()
        guard let item else { return nil }
        let record = item.system.flatMap(Self.decodeRecord)
            ?? CKRecord(recordType: Self.recordType, recordID: recordID)
        record["json"] = item.json
        record["mod"] = item.mod
        return record
    }

    private static func encodeSystemFields(_ record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    private static func decodeRecord(_ data: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        let record = CKRecord(coder: coder)
        coder.finishDecoding()
        return record
    }

    private func persist() {
        lock.lock()
        let snapshot = store
        lock.unlock()
        io.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: Self.storeURL, options: .atomic)
            }
        }
    }
}
