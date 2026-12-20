<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="ios/OrchardRemote/Assets.xcassets/AppIcon.appiconset/AppIcon-Dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="ios/OrchardRemote/Assets.xcassets/AppIcon.appiconset/AppIcon.png" />
    <img alt="AndroidTV Remote Logo" src="ios/OrchardRemote/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="128" />
  </picture>
</p>

<h1 align="center">AndroidTV Remote (<code>AndroidTV-Controller</code>)</h1>

<p align="center">
  Native Apple TV Remote-style iPhone app and lightweight Android TV companion service for Android TV / Google TV devices.
</p>

## Highlights

- **Apple TV Remote Experience on iPhone**: Pure OLED black SwiftUI interface with velocity-aware touchpad, one-tap switch to a polar 4-quadrant D-pad, CoreHaptics tactile feedback, and hardware side volume button interception.
- **Hybrid Dual-Channel Architecture**:
  1. **Native Control Plane (`ATVRemoteKit`, TCP `6467` pairing / `6466` control)**: Pure-Swift implementation of Google's Android TV Remote Protocol v2 over TLS + varint-framed Protobuf for ~10 ms navigation, volume sync, HDMI-CEC power wake/sleep, and UTF-8 IME text input.
  2. **Companion Enhancement Plane (`Tx5Companion`, mDNS `_tx5companion._tcp`, port `8766`)**: Lightweight Kotlin foreground service exposing local HTTP + WebSocket APIs for:
     - **Adaptive Media Hub**: Real scrubbable timeline (`seekTo`), playback speed, queue, and artwork for players publishing Android `MediaSession`; blind-scrub gesture rail + `±10s` fallback for players without `MediaSession`.
     - **Quick App Launcher**: Lists installed Leanback apps with cached high-DPI icons and one-tap launching.
     - **QR Code Pairing**: Scan the QR code shown by the TV companion app to pair and optionally auto-complete the Android TV Remote v2 PIN.
     - **HDMI-CEC Standby Mode**: Toggle between sleeping both TV and box via CEC or sleeping the box only (when `WRITE_SECURE_SETTINGS` is granted).
- **iOS 18 System Integration**: Control Center quick action tiles and Lock Screen / Dynamic Island Live Activity (`OrchardWidgets`).
- **Localization**: English and Simplified Chinese via Apple String Catalogs.

## Repository Layout

```text
AndroidTV-Controller/
├── protocol/                  # Shared protocol definitions & API schema
│   ├── atvremote2/            # Android TV Remote v2 pairing & remote .proto specs
│   └── companion-api.md       # Companion HTTP + WebSocket + mDNS API spec
├── android-companion/         # Kotlin Android TV companion APK
├── ios/                       # SwiftUI iOS 18+ app + widgets
│   ├── project.yml            # XcodeGen specification
│   ├── Packages/
│   │   ├── ATVRemoteKit/      # Pure-Swift Android TV Remote v2 client
│   │   └── CompanionClient/   # Pure-Swift Companion HTTP/WebSocket client
│   ├── OrchardRemote/         # Main iOS app UI, Touchpad/D-Pad, Hardware Volume
│   ├── OrchardWidgets/        # iOS 18 Control Center & Live Activity extension
│   └── Shared/                # Shared models, settings, and App Intents
└── scripts/
    └── deploy-companion.sh    # Build, install, and grant permissions via ADB
```

## Getting Started

### Prerequisites

- **iOS**: macOS with Xcode 16+ (Swift 6), [XcodeGen](https://github.com/yonaskolb/XcodeGen), and an Apple Developer account for device signing.
- **Android Companion**: JDK 17/21, Android SDK (API 36), Gradle 8.11+, and `adb` enabled on your Android TV device.

### 1. Build & Deploy Android Companion

Connect to your Android TV over LAN ADB and run:

```bash
TV_HOST=192.168.1.100 ./scripts/deploy-companion.sh
```

Or build the APK manually:

```bash
cd android-companion
./gradlew testDebugUnitTest assembleDebug
adb connect 192.168.1.100:5555
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

After installation, grant optional enhanced permissions via ADB if desired:
- **MediaSession progress & controls**:
  ```bash
  adb shell cmd notification allow_listener dev.moooyo.tx5companion/dev.moooyo.tx5companion.media.CompanionNotificationListener
  ```
- **CEC vs. box-only power toggle**:
  ```bash
  adb shell pm grant dev.moooyo.tx5companion android.permission.WRITE_SECURE_SETTINGS
  ```
- **Fallback title extraction, text injection & QR auto-PIN**: append `dev.moooyo.tx5companion/dev.moooyo.tx5companion.accessibility.Tx5AccessibilityService` to `enabled_accessibility_services` without overwriting existing accessibility services.

### 2. Build & Run the iOS App

1. Update `PRODUCT_BUNDLE_IDENTIFIER`, `DEVELOPMENT_TEAM`, and App Group identifiers in `ios/project.yml` (and `ios/Shared/AppSettings.swift`) to match your own Apple Developer team.
2. Generate the Xcode project and open it:
   ```bash
   xcodegen generate --spec ios/project.yml
   open ios/OrchardRemote.xcodeproj
   ```
3. Run unit tests for the Swift packages:
   ```bash
   swift test --package-path ios/Packages/ATVRemoteKit
   swift test --package-path ios/Packages/CompanionClient
   ```

## Security & Network Scope

- The Android TV Remote Protocol v2 channel uses mutual TLS (self-signed RSA-2048 client certificate stored in Keychain).
- The Companion channel uses local HTTP/WebSocket on port `8766` authenticated with a paired 256-bit Bearer token. It does not use TLS and, when Accessibility access is granted, can read on-screen pairing PINs and inject text.
- **Intended for trusted private home LANs only.** Do not expose port `8766` to the public internet or untrusted networks.

## License

This project is licensed for **non-commercial use only**. See [LICENSE](LICENSE) for full terms.
