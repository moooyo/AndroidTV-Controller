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
                    .onOpenURL { url in
                        viewModel.handleIncomingURL(url)
                    }
            }
            #else
            ContentView(viewModel: viewModel)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    viewModel.handleIncomingURL(url)
                }
            #endif
        }
    }
}
