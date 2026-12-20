<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/logo-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="docs/logo-light.png" />
    <img alt="AndroidTV Remote Logo" src="docs/logo-light.png" width="112" />
  </picture>
</p>

<h1 align="center">AndroidTV Remote</h1>

<p align="center">
  Apple TV Remote-style native iPhone app and lightweight Android TV companion service for Android TV / Google TV devices.
</p>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <img alt="iOS 18+" src="https://img.shields.io/badge/iOS-18%2B-000000?style=flat-square&logo=apple" />
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white" />
  <img alt="Android TV API 29+" src="https://img.shields.io/badge/Android%20TV-API%2029%2B-3DDC84?style=flat-square&logo=android&logoColor=white" />
  <img alt="Non-Commercial License" src="https://img.shields.io/badge/License-Non--Commercial-blue?style=flat-square" />
</p>

---

## Screenshots

| Remote & Timeline | App Launcher | Media Info & Queue | Lock Screen & Widgets |
| :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/01-remote-playing.png" width="200" alt="Remote Playing" /> | <img src="docs/screenshots/02-app-launcher.png" width="200" alt="App Launcher Popover" /> | <img src="docs/screenshots/03-media-info.png" width="200" alt="Media Info Sheet" /> | <img src="docs/screenshots/04-lockscreen-widgets.png" width="200" alt="Lock Screen Live Activity & Widgets" /> |

## Architecture

A hybrid dual-channel design pairs Google's built-in **Android TV Remote Protocol v2** with an optional lightweight **Android TV Companion** service so navigation stays system-native while media progress, app icons, and quick widgets work seamlessly.

```mermaid
flowchart LR
    subgraph iPhone ["iPhone (SwiftUI · iOS 18+)"]
        App["AndroidTV Remote App<br/>Touchpad · D-Pad · Hardware Volume"]
        Ext["OrchardWidgets<br/>Control Center · Dynamic Island · Live Activity"]
        Kit["ATVRemoteKit<br/>TLS + Varint Protobuf"]
        Client["CompanionClient<br/>HTTP + WebSocket + mDNS"]
        App --> Kit
        App --> Client
        Ext --> Client
    end

    subgraph TV ["Android TV / Google TV"]
        GService["Google TV Remote Service<br/>TCP 6466 / 6467"]
        Companion["Companion Service<br/>HTTP / WS :8766"]
        Media["MediaSession & AudioPlayback"]
        Dock["Leanback App Dock & Icons"]
        A11y["Optional Accessibility & CEC"]
        Companion --> Media
        Companion --> Dock
        Companion --> A11y
    end

    Kit <-->|"Mutual TLS · ~10 ms keys, volume, CEC, IME"| GService
    Client <-->|"Bearer Auth · Now Playing, seekTo, apps, QR PIN"| Companion
```

## Features

- **Apple TV Remote UI & Haptics**: Pure OLED black SwiftUI surface with velocity-aware swipe navigation, instant toggle to a 4-quadrant circular D-pad, pre-compiled CoreHaptics feedback, and hardware side volume button interception (with system HUD hidden).
- **Adaptive 3-Tier Media Hub**:
  - **Tier 1 (`MediaSession`)**: Live scrubbable progress bar (`seekTo`), buffered layer, playback speed selector, upcoming queue, and artwork for players publishing Android `MediaSession` (e.g. YouTube TV, Plezy, Plex, ExoPlayer/Media3 apps).
  - **Tier 2 (`AudioPlayback` Fallback)**: Blind-scrub gesture rail + `±10s` step controls and best-effort title extraction for players without `MediaSession` (e.g. BV, PureLive).
  - **Tier 3 (`Idle`)**: Automatically collapses Now Playing on the launcher to maximize touchpad area.
- **Quick App Launcher & QR Pairing**: Long-press the TV button for a 120 Hz popover of installed Leanback apps with cached high-DPI icons; scan the Companion QR code on TV to pair and auto-complete the Remote v2 PIN.
- **Real-Time TV Keyboard Sync**: Automatically opens an inline iPhone keyboard when the TV IME appears, with live bidirectional text sync.
- **HDMI-CEC Power Modes**: Switch between sleeping both TV and box via HDMI-CEC or sleeping only the box.
- **iOS 18 System Integration**: Control Center action tiles, Lock Screen Live Activity, and Dynamic Island playback/volume controls.
- **Localization**: Built-in English and Simplified Chinese via Apple String Catalogs.

## Controls & Gestures

| Control | Tap | Press & Hold |
| --- | --- | --- |
| **Touchpad** | Select (`DPAD_CENTER`) | Context menu / long Select |
| **Back (`‹`)** | Back | Return to Home screen |
| **TV (`📺`)** | Home screen | Open Quick App Launcher popover |
| **Power (`⏻`)** | Wake TV (when asleep) | Sleep TV / Box (follows CEC standby mode) |
| **`-10s` / `+10s`** | Jump backward / forward 10 s | Previous / Next track (when supported) |
| **iPhone Volume Keys** | Adjust TV volume directly | Continuous volume steps |

## Repository Layout

```text
AndroidTV-Controller/
├── protocol/                  # Protocol definitions & API documentation
│   ├── atvremote2/            # Android TV Remote v2 pairing & remote .proto specs
│   └── companion-api.md       # Companion HTTP + WebSocket + mDNS API spec
├── android-companion/         # Kotlin Android TV companion APK
├── ios/                       # SwiftUI iOS 18+ app & widget extension
│   ├── project.yml            # XcodeGen project specification
│   ├── Packages/
│   │   ├── ATVRemoteKit/      # Pure-Swift Android TV Remote v2 client
│   │   └── CompanionClient/   # Pure-Swift Companion HTTP/WebSocket client
│   ├── OrchardRemote/         # Main iOS app UI, Touchpad/D-Pad, Hardware Volume
│   ├── OrchardWidgets/        # iOS 18 Control Center & Live Activity extension
│   └── Shared/                # Shared models, App Group settings & App Intents
└── scripts/
    └── deploy-companion.sh    # Build, install, and grant ADB permissions
```

## Getting Started

### Prerequisites

- **iOS**: macOS with Xcode 16+ (Swift 6), [XcodeGen](https://github.com/yonaskolb/XcodeGen), and an Apple Developer account for device signing.
- **Android Companion**: JDK 17/21, Android SDK (API 36), Gradle 8.11+, and LAN `adb` enabled on your Android TV device.

### 1. Build & Deploy Android Companion

```bash
TV_HOST=192.168.1.100 ./scripts/deploy-companion.sh
```

Or build and install manually:

```bash
cd android-companion
./gradlew testDebugUnitTest assembleDebug
adb connect 192.168.1.100:5555
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

#### Optional ADB Permissions (Recommended)

| Feature | Command |
| --- | --- |
| MediaSession timeline, speed & queue | `adb shell cmd notification allow_listener dev.moooyo.tx5companion/dev.moooyo.tx5companion.media.CompanionNotificationListener` |
| HDMI-CEC vs. box-only standby toggle | `adb shell pm grant dev.moooyo.tx5companion android.permission.WRITE_SECURE_SETTINGS` |
| Fallback titles, IME text sync & QR auto-PIN | Append `dev.moooyo.tx5companion/dev.moooyo.tx5companion.accessibility.Tx5AccessibilityService` to `enabled_accessibility_services` (do not overwrite existing services) |

### 2. Build & Run the iOS App

1. Update `PRODUCT_BUNDLE_IDENTIFIER`, `DEVELOPMENT_TEAM`, and App Group identifiers in `ios/project.yml` and `ios/Shared/AppSettings.swift` to match your Apple Developer team.
2. Generate and open the Xcode project:
   ```bash
   xcodegen generate --spec ios/project.yml
   open ios/OrchardRemote.xcodeproj
   ```
3. Run the Swift Package unit tests:
   ```bash
   swift test --package-path ios/Packages/ATVRemoteKit
   swift test --package-path ios/Packages/CompanionClient
   ```

> **Note on Naming**: Internal target names (`OrchardRemote`, `Tx5Companion`) are kept for bundle/module compatibility; the app works with any Android TV / Google TV device running Google's Android TV Remote Service.

## Security & Network Scope

- **Native Control Channel (`6466`/`6467`)**: Encrypted via mutual TLS using a self-signed RSA-2048 client certificate stored in the iOS Keychain.
- **Companion Channel (`8766`)**: Runs plain HTTP/WebSocket on the local LAN authenticated with a paired 256-bit Bearer token. When Accessibility access is enabled, it can read on-screen pairing PINs and inject text.
- **Trusted LAN Only**: Intended strictly for private home networks. Do not expose port `8766` to the public internet or untrusted networks.

## License

This project is licensed for **non-commercial use only**. See [LICENSE](LICENSE) for full terms.
