import AppKit
import MixerCore
import SwiftUI

/// `--snapshot file.png` draws the menu, with its settings, plain look and shortcut panel in files beside it, with the real apps and devices and a sample setting, for checking the layout without clicking.
@MainActor
enum Snapshot {
    static func run(path: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let speakers = AudioDevice.all().last { $0.id != AudioDevice.current()?.id }
        let model = MixerModel(preview: ["com.spotify.client": AppSetting(volume: 0.6, muted: false, output: speakers?.uid, equalizer: Equalizer([6, 3, 0, -2, 4])),
                                          "local.faders.app": AppSetting(volume: 1, muted: true)])
        model.start()
        model.menuChanged(open: true)
        let view = NSHostingView(rootView: MixerView().environment(model).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 340, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        window.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            save(view, in: window, to: path)
            func page(_ view: some View) -> NSView { NSHostingView(rootView: view.environment(model).background(Color(nsColor: .windowBackgroundColor))) }
            save(page(MixerView(showsSettings: true)), in: window, to: path + ".settings.png")
            save(page(MixerView(showsOutputs: true)), in: window, to: path + ".outputs.png")
            save(page(MixerView(equalized: "com.spotify.client")), in: window, to: path + ".equalizer.png")
            model.look.accent = .purple
            model.look.slider = .line
            save(page(MixerView()), in: window, to: path + ".plain.png")
            let sample = LevelOverlay.Content(icon: app.applicationIconImage, title: "Spotify", setting: AppSetting(volume: 0.65, muted: false))
            save(NSHostingView(rootView: OverlayView(content: sample)), in: window, to: path + ".panel.png")
            exit(0)
        }
        app.run()
    }

    private static func save(_ view: NSView, in window: NSWindow, to path: String) {
        window.contentView = view
        window.setContentSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
