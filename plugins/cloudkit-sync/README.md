# clearday-cloudkit-sync

Clearday's iCloud sync plugin for Capacitor (iOS 17+ / macOS 14+), built on CloudKit's `CKSyncEngine`.

It is installed as a local dependency (`"clearday-cloudkit-sync": "file:plugins/cloudkit-sync"`), so `npx cap sync` adds it to the Xcode project automatically. Setup steps are in the main README under "Turning on iCloud sync".

## JavaScript API (`Capacitor.Plugins.CloudKitSync`)

| Call | Does |
|---|---|
| `status()` | `{ state, message, running }` |
| `start()` | Starts syncing if iCloud is available. Returns `{ state, message }`. |
| `stop()` | Stops syncing. Local data is kept. |
| `save({ items: [{ id, json, mod }] })` | Queues items for upload. `json` is the item as a JSON string; `mod` is a millisecond timestamp. |
| `remove({ ids })` | Queues deletions. |
| `syncNow()` | Fetches, then sends, right away. |
| `reset()` | Forgets local sync state; the next start downloads everything again. |

Events: `changes` `{ upserts: [{ id, json, mod }], deletions: [id] }`, `status` `{ state, message }`, and `zoneDeleted`.

States: `available`, `noAccount`, `restricted`, `temporarilyUnavailable`, `notConfigured` (no `CloudKitContainerIdentifier` in Info.plist), `unsupported` (older OS), `syncing`, `idle`, `error`.
