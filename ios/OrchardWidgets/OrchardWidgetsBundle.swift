import SwiftUI
import WidgetKit

@main
struct OrchardWidgetsBundle: WidgetBundle {
    var body: some Widget {
        OrchardLiveActivityWidget()
        OpenOrchardRemoteControl()
        TVPlayPauseControl()
        TVMuteControl()
        TVVolumeUpControl()
        TVVolumeDownControl()
    }
}
