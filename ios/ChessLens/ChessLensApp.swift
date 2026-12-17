import SwiftUI
import UIKit

@main
struct ChessLensApp: App {
    @StateObject private var model = ChessModel()
    init() { SelfTest.runIfRequested() }

    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .onOpenURL { url in Task { await model.glasses.handleURL(url) } }
                // Keep the screen on while ChessLens is open, so iOS never locks the phone and stops the camera mid-game.
                .modifier(MacLinkUI())
                .onAppear {
                    UIApplication.shared.isIdleTimerDisabled = true
                    MacLink.shared.attach(model)
                    if ProcessInfo.processInfo.arguments.contains("-uishots") {
                        Task { try? await Task.sleep(nanoseconds: 14_000_000_000); UISnapshots.render(model: model) }
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    UIApplication.shared.isIdleTimerDisabled = phase == .active
                    if phase == .active { MacLink.shared.resume() }
                    if phase == .background {
                        model.stopSpeech()
                        model.stopLive()
                        model.phone.stop()
                        Task { await model.glasses.endSession() }
                    }
                }
        }
    }
}
