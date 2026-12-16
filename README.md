# Clearday

A calm, minimal to-do app with power features: natural-language entry, nested subtasks, sections, rich to-do content (text, headings, bullets, numbered and checkbox lists), flexible repeats, reminders, drag-to-place, themes including OLED black, and a pluggable AI assistant.

The app is one web page (`web/index.html`) wrapped as native iOS, iPadOS, macOS (Catalyst) and Android apps with [Capacitor](https://capacitorjs.com).

## Project layout

| Path | What it is |
|---|---|
| `web/index.html` | The whole app: HTML, CSS and JavaScript. This is the file you edit. |
| `scripts/build.mjs` | Copies `web/` into `www/`, which Capacitor packages. |
| `capacitor.config.json` | App id, name and plugin settings. |
| `ios/` | Xcode project (Swift Package Manager, no CocoaPods). |
| `android/` | Android Studio project. |
| `resources/` | Source icon and splash images. Regenerate platform assets from these. |

## Requirements

- Node.js 24 or later (the Capacitor 9 CLI requires it)
- For iPhone, iPad and Mac: a Mac with the latest Xcode and an Apple Developer account for devices and the App Store
- For Android: Android Studio with a recent Android SDK

## First run

```bash
npm install
npm run ios        # builds, syncs and opens Xcode
npm run android    # builds, syncs and opens Android Studio
```

In Xcode pick your team under Signing & Capabilities, choose a simulator or your device, and press Run. In Android Studio press Run.

To try the web version in a browser: `npm run build && npm run serve`, then open http://localhost:8080.

### Before you publish

1. Change `appId` in `capacitor.config.json` from `com.yourcompany.clearday` to your own reverse-domain id, then run `npx cap sync`. Also update the bundle identifier in Xcode and `applicationId` in `android/app/build.gradle` to match.
2. Replace the images in `resources/` if you want a different icon, then run:
   ```bash
   npx @capacitor/assets generate --iconBackgroundColor '#2a7ef5' --splashBackgroundColor '#ffffff' --splashBackgroundColorDark '#000000'
   ```

## Day-to-day workflow

1. Edit `web/index.html`.
2. `npm run sync` to copy it into both native projects.
3. Run from Xcode or Android Studio.

## What the native layer does

The page detects when it runs inside the app (`window.Capacitor`) and switches on:

- **Device storage** with `@capacitor/preferences`, so to-dos survive restarts and storage clean-ups.
- **Real reminder notifications** with `@capacitor/local-notifications`. Tapping one opens that to-do.
- **Haptics** when you drag the + button, drop it, and complete a to-do.
- **Safe areas** around the notch and home indicator, and a status bar that follows the theme.

In a browser none of this runs, and the page behaves as before.

## Feature status

| Feature | Status |
|---|---|
| To-dos, subtasks, sections, repeats, reminders, themes, layouts, drag-to-place | Working |
| Local notifications | Working in the app |
| Natural-language entry (built-in parser) | Working |
| Sync: iCloud, Google Drive, Dropbox, OneDrive, WebDAV | Settings and setup steps in place; sync engines still to build |
| AI providers: Claude API, OpenAI, Gemini, Apple Intelligence, Ollama, OpenAI-compatible | Settings and setup steps in place; clients still to build |
| Google Calendar events and adding to-dos to it | Still to build for the app |
| Image Playground for list icons | Still to build (needs a small native plugin) |

Each sync and AI option in Settings has a "Notes for the app build" section with the intended API approach.

## Suggested next steps

1. Run it on a phone and tune the feel: spacing, haptics, keyboard behaviour.
2. Move storage from one JSON blob to SQLite (`@capacitor-community/sqlite`) once lists grow.
3. Add iCloud sync with a small Swift plugin around CloudKit's `CKSyncEngine`.
4. Add the first bring-your-own-key AI provider, keeping keys in the Keychain or Keystore.
5. Add an Image Playground plugin for list icons on Apple devices.
