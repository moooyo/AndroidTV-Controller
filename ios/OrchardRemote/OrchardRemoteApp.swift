import SwiftUI

@main
struct OrchardRemoteApp: App {
    @State private var viewModel = RemoteViewModel()

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if let previewScene = UIPreviewScene.current {
                DebugPreviewRootView(scene: previewScene)
            } else {
                ContentView(viewModel: viewModel)
                    .preferredColorScheme(.dark)
            }
            #else
            ContentView(viewModel: viewModel)
                .preferredColorScheme(.dark)
            #endif
        }
    }
}
