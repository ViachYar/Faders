import AppKit
import MixerCore
import SwiftUI

/// The small panel that shows what a shortcut did, since the menu is closed at the time.
@MainActor
final class LevelOverlay {
    struct Content {
        let icon: NSImage?
        let title: String
        let setting: AppSetting?
        var color = Color.accentColor

        var level: String? { setting.map { $0.muted ? "Muted" : "\(Int(($0.volume * 100).rounded()))%" } }
    }

    private var panel: NSPanel?
    private var hiding: Task<Void, Never>?
    private var announcing: Task<Void, Never>?

    func show(_ content: Content) {
        let panel = panel ?? makePanel()
        self.panel = panel
        let view = NSHostingView(rootView: OverlayView(content: content))
        panel.contentView = view
        panel.setContentSize(view.fittingSize)
        // The screen with the keyboard focus.
        if let frame = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.minY + 90))
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        hiding?.cancel()
        hiding = Task {
            try? await Task.sleep(for: .seconds(1.3))
            if !Task.isCancelled { panel.orderOut(nil) }
        }
        // VoiceOver never reaches this panel. Speak once, after a held key has stopped repeating.
        announcing?.cancel()
        announcing = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let text = [content.title, content.level].compactMap { $0 }.joined(separator: ", ")
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        return panel
    }
}

struct OverlayView: View {
    let content: LevelOverlay.Content

    var body: some View {
        HStack(spacing: 12) {
            if let icon = content.icon { Image(nsImage: icon).resizable().frame(width: 34, height: 34) }
            VStack(alignment: .leading, spacing: 6) {
                Text(content.title).font(.callout.weight(.medium)).lineLimit(1)
                if let setting = content.setting {
                    HStack(spacing: 8) {
                        ZStack(alignment: .leading) {
                            Capsule().fill(.primary.opacity(0.18))
                            Capsule().fill(setting.volume > 1 ? .orange : content.color)
                                .frame(width: 150 * setting.volume / AppSetting.maxVolume)
                                .opacity(setting.muted ? 0.3 : 1)
                        }
                        .frame(width: 150, height: 6)
                        Text(content.level ?? "")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                    }
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
