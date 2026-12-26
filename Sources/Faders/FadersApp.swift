import AppKit
import MixerCore
import SwiftUI

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--tone"), args.count > i + 1 { LiveCheck.playTone(deviceUID: args[i + 1]) }
        if let i = args.firstIndex(of: "--live-check"), args.count > i + 1 { LiveCheck.run(deviceUID: args[i + 1]) }
        if let i = args.firstIndex(of: "--snapshot"), args.count > i + 1 { return MainActor.assumeIsolated { Snapshot.run(path: args[i + 1]) } }
        FadersApp.main()
    }
}

struct FadersApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra("Faders", systemImage: delegate.model.mainMuted ? "speaker.slash.fill" : delegate.model.look.icon.rawValue) {
            MixerView().environment(delegate.model)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = MixerModel()
    private var signals: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_: Notification) {
        // Two copies would both mute and replay the same apps.
        guard Self.claimOnlyCopy() else { exit(0) }
        model.start()
        // Quit properly on `kill` and Ctrl-C too, so apps get their own volume back.
        signals = [SIGTERM, SIGINT].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            source.resume()
            return source
        }
    }

    /// The lock lasts until this process ends. Waits a little, in case an old copy is just quitting.
    private static func claimOnlyCopy() -> Bool {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("local.faders.app.lock").path
        let descriptor = open(file, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return true }
        for _ in 0..<20 {
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return true }
            usleep(100_000)
        }
        return false
    }

    func applicationWillTerminate(_: Notification) { model.stop() }
}
