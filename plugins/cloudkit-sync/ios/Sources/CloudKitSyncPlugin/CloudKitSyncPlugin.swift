import Foundation
import Capacitor
import CloudKit

/// Capacitor bridge for Clearday's iCloud sync.
///
/// JavaScript API (window.Capacitor plugin "CloudKitSync"):
///   status()                          -> { state, message, running }
///   start()                           -> { state, message }   starts syncing when iCloud is available
///   stop()                            -> {}                   stops syncing, keeps local data
///   save({ items: [{ id, json, mod }] }) queue items for upload (json = the item as a JSON string, mod = ms timestamp)
///   remove({ ids: [String] })         queue deletions
///   syncNow()                         fetch then send right away
///   reset()                           forget local sync state (next start re-downloads everything)
/// Events:
///   "changes"     { upserts: [{ id, json, mod }], deletions: [id] }   changes from other devices
///   "status"      { state, message }   state: syncing | idle | noAccount | error | ...
///   "zoneDeleted" {}                   the user deleted Clearday's iCloud data
///
/// States from status/start: available, noAccount, restricted, temporarilyUnavailable,
/// notConfigured (CloudKitContainerIdentifier missing from Info.plist), unsupported (iOS < 17), error.
@objc(CloudKitSyncPlugin)
public class CloudKitSyncPlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "CloudKitSyncPlugin"
    public let jsName = "CloudKitSync"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "status", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "start", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "stop", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "save", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "remove", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "syncNow", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "reset", returnType: CAPPluginReturnPromise)
    ]

    /// Holds a SyncCoordinator (iOS 17+). Typed as AnyObject so this class still loads on iOS 16.
    private var coordinator: AnyObject?

    /// The CloudKit container comes from Info.plist so the app never touches CloudKit
    /// (which would crash) until the iCloud capability has been set up in Xcode.
    private var containerIdentifier: String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "CloudKitContainerIdentifier") as? String,
              value.hasPrefix("iCloud."), value.count > "iCloud.".count else { return nil }
        return value
    }

    private static let notConfigured: [String: Any] = [
        "state": "notConfigured",
        "message": "iCloud isn’t set up in this build yet. Add the iCloud capability in Xcode and set CloudKitContainerIdentifier in Info.plist."
    ]
    private static let unsupported: [String: Any] = [
        "state": "unsupported",
        "message": "iCloud sync needs iOS 17, iPadOS 17 or macOS 14 or later."
    ]

    static func accountState(_ container: CKContainer) async -> (String, String) {
        do {
            switch try await container.accountStatus() {
            case .available: return ("available", "iCloud is on.")
            case .noAccount: return ("noAccount", "Sign in to iCloud in Settings to sync.")
            case .restricted: return ("restricted", "iCloud is restricted on this device.")
            case .temporarilyUnavailable: return ("temporarilyUnavailable", "iCloud is temporarily unavailable. Check Settings → your name → iCloud.")
            case .couldNotDetermine: return ("unknown", "Couldn’t check your iCloud account.")
            @unknown default: return ("unknown", "Couldn’t check your iCloud account.")
            }
        } catch {
            return ("error", error.localizedDescription)
        }
    }

    @objc func status(_ call: CAPPluginCall) {
        guard #available(iOS 17.0, *) else { call.resolve(Self.unsupported); return }
        guard let id = containerIdentifier else { call.resolve(Self.notConfigured); return }
        let running = coordinator != nil
        Task {
            let (state, message) = await Self.accountState(CKContainer(identifier: id))
            call.resolve(["state": state, "message": message, "running": running])
        }
    }

    @objc func start(_ call: CAPPluginCall) {
        guard #available(iOS 17.0, *) else { call.resolve(Self.unsupported); return }
        guard let id = containerIdentifier else { call.resolve(Self.notConfigured); return }
        Task { @MainActor in
            let (state, message) = await Self.accountState(CKContainer(identifier: id))
            guard state == "available" else {
                call.resolve(["state": state, "message": message])
                return
            }
            if self.coordinator == nil {
                self.coordinator = SyncCoordinator(containerIdentifier: id) { [weak self] event, data in
                    self?.notifyListeners(event, data: data)
                }
            }
            (self.coordinator as? SyncCoordinator)?.fetchSoon()
            call.resolve(["state": "available", "message": message])
        }
    }

    @objc func stop(_ call: CAPPluginCall) {
        coordinator = nil
        call.resolve()
    }

    @objc func save(_ call: CAPPluginCall) {
        guard #available(iOS 17.0, *), let sync = coordinator as? SyncCoordinator else {
            call.reject("iCloud sync isn’t running.", "NOT_RUNNING")
            return
        }
        var list: [SyncCoordinator.Item] = []
        for object in call.getArray("items", JSObject.self) ?? [] {
            guard let id = object["id"] as? String, !id.isEmpty, let json = object["json"] as? String else { continue }
            let mod = (object["mod"] as? NSNumber)?.doubleValue ?? Date().timeIntervalSince1970 * 1000
            list.append(SyncCoordinator.Item(id: id, json: json, mod: mod, system: nil))
        }
        sync.saveLocal(list)
        call.resolve(["queued": list.count])
    }

    @objc func remove(_ call: CAPPluginCall) {
        guard #available(iOS 17.0, *), let sync = coordinator as? SyncCoordinator else {
            call.reject("iCloud sync isn’t running.", "NOT_RUNNING")
            return
        }
        let ids = (call.getArray("ids", String.self) ?? []).filter { !$0.isEmpty }
        sync.removeLocal(ids)
        call.resolve(["queued": ids.count])
    }

    @objc func syncNow(_ call: CAPPluginCall) {
        guard #available(iOS 17.0, *), let sync = coordinator as? SyncCoordinator else {
            call.reject("iCloud sync isn’t running.", "NOT_RUNNING")
            return
        }
        Task {
            do {
                try await sync.syncNow()
                call.resolve()
            } catch {
                call.reject(error.localizedDescription, "SYNC_FAILED")
            }
        }
    }

    @objc func reset(_ call: CAPPluginCall) {
        coordinator = nil
        if #available(iOS 17.0, *) { SyncCoordinator.deleteLocalState() }
        call.resolve()
    }
}
