import AppIntents
import SwiftUI
import WidgetKit

/// iOS 18 Control Center tile that launches Orchard Remote directly.
struct OpenOrchardRemoteControl: ControlWidget {
    static let kind = "dev.moooyo.androidtvcontroller.control.open"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: OpenOrchardRemoteIntent()) {
                Label("TV Remote", systemImage: "appletvremote.gen4.fill")
            }
        }
        .displayName("TV Remote")
        .description("Open AndroidTV Remote to control your paired Android TV.")
    }
}

/// iOS 18 Control Center tile that toggles Play / Pause on the paired TV.
struct TVPlayPauseControl: ControlWidget {
    static let kind = "dev.moooyo.androidtvcontroller.control.playpause"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: TVPlayPauseIntent()) {
                Label("Play/Pause", systemImage: "playpause.fill")
            }
        }
        .displayName("TV Play/Pause")
        .description("Toggle media playback on your paired Android TV.")
    }
}

/// iOS 18 Control Center tile that toggles Mute on the paired TV.
struct TVMuteControl: ControlWidget {
    static let kind = "dev.moooyo.androidtvcontroller.control.mute"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: TVMuteIntent()) {
                Label("Mute", systemImage: "speaker.slash.fill")
            }
        }
        .displayName("TV Mute")
        .description("Toggle audio mute on your paired Android TV.")
    }
}

/// iOS 18 Control Center tile that increases volume on the paired TV.
struct TVVolumeUpControl: ControlWidget {
    static let kind = "dev.moooyo.androidtvcontroller.control.volumeup"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: TVVolumeStepIntent(delta: 1)) {
                Label("Vol +", systemImage: "speaker.plus.fill")
            }
        }
        .displayName("TV Volume +")
        .description("Raise volume on your paired Android TV.")
    }
}

/// iOS 18 Control Center tile that decreases volume on the paired TV.
struct TVVolumeDownControl: ControlWidget {
    static let kind = "dev.moooyo.androidtvcontroller.control.volumedown"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: TVVolumeStepIntent(delta: -1)) {
                Label("Vol -", systemImage: "speaker.minus.fill")
            }
        }
        .displayName("TV Volume -")
        .description("Lower volume on your paired Android TV.")
    }
}
