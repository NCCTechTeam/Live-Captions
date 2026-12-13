import SwiftUI

@main
struct LiveCaptionsApp: App {
    @StateObject private var engine = CaptionEngine()

    var body: some Scene {
        Window("Live Captions", id: "control") {
            ControlView()
                .environmentObject(engine)
        }
        .defaultSize(width: 460, height: 760)

        // Caption output window: capture this in OBS (Window Capture + chroma/luma key),
        // or drag it full screen onto a second display feeding your switcher.
        Window("Caption Output", id: "output") {
            CaptionOutputView(display: engine.display)
                .environmentObject(engine)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)

        // Caption editor: a lazily drawn list, so long services stay fast.
        Window("Captions", id: "captions") {
            CaptionListView()
                .environmentObject(engine)
        }
        .defaultSize(width: 560, height: 720)
    }
}
