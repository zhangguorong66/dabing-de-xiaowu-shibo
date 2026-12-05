import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    let recorder = Recorder()
    private var awaitingSave = false
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard recorder.phase.busy else { return .terminateNow }
        if !awaitingSave {
            awaitingSave = true
            recorder.didSave = { sender.reply(toApplicationShouldTerminate: true) }
            if recorder.phase != .saving { recorder.stop() }
        }
        return .terminateLater
    }
}

@main
struct StudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        Window("大冰的小屋 · 拾播", id: "studio") {
            Workbench(model: delegate.recorder)
        }.defaultSize(width: 1060, height: 660)
        .windowResizability(.contentMinSize)
    }
}
