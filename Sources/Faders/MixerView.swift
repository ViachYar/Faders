import MixerCore
import SwiftUI

struct MixerView: View {
    @Environment(MixerModel.self) private var model
    @State var showsSettings = false
    /// The app whose equalizer is open.
    @State var equalized: String?
    @State var showsOutputs = false

    var body: some View {
        let look = model.look, margin = look.size.margin
        VStack(alignment: .leading, spacing: 0) {
            if showsSettings { SettingsPage { showsSettings = false } } else { mixer }
            if let notice = model.notice {
                Text(notice).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, margin).padding(.bottom, 8)
            }
            if !showsSettings {
                Divider()
                HStack {
                    Button { showsSettings = true } label: { Image(systemName: "gearshape") }
                        .help("Settings")
                        .accessibilityLabel("Settings")
                    Spacer()
                    Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
                }
                .controlSize(.small)
                .padding(.horizontal, margin).padding(.vertical, 8)
            }
        }
        .frame(width: look.size.width)
        .tint(look.accent.color)
        .onChange(of: showsSettings) { model.notice = nil } // it belongs to the page it appeared on
        .background(WindowVisibility { open in
            model.menuChanged(open: open)
            if !open {
                showsSettings = false
                equalized = nil
                showsOutputs = false
            }
        })
    }

    @ViewBuilder private var mixer: some View {
        let margin = model.look.size.margin
        OutputSection(isOpen: $showsOutputs).padding(margin)
        Divider()
        if model.look.showsMicrophone, !model.inputs.isEmpty {
            InputSection().padding(.horizontal, margin).padding(.vertical, 10)
            Divider()
        }
        if model.permission == .denied || model.permission == .notDetermined {
            PermissionNotice().padding(margin)
            Divider()
        }
        AppList(equalized: $equalized)
    }
}

private struct OutputSection: View {
    @Environment(MixerModel.self) private var model
    @Binding var isOpen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                MuteButton(muted: model.mainMuted, level: model.mainVolume ?? 1, name: "output", action: model.toggleMainMute)
                    .disabled(model.device?.canMute != true)
                if let volume = model.mainVolume {
                    Slider(value: Binding(get: { volume }, set: model.setMainVolume), in: 0...1)
                        .accessibilityLabel("Output volume")
                    Percent(value: volume)
                } else {
                    Text("Use the volume control on this device").font(.caption).foregroundStyle(.secondary)
                }
            }
            // The one in use stays on top, and the rest open below it.
            let current = model.devices.first { $0.id == model.device?.id }
            let others = model.devices.filter { $0.id != current?.id }
            VStack(spacing: 2) {
                if let current {
                    DeviceRow(device: current, isOpen: others.isEmpty ? nil : isOpen) { if !others.isEmpty { isOpen.toggle() } }
                }
                if isOpen || current == nil {
                    ForEach(others) { device in
                        DeviceRow(device: device) {
                            model.select(device)
                            isOpen = false
                        }
                    }
                }
            }
                .padding(.horizontal, -6)
        }
    }
}

private struct InputSection: View {
    @Environment(MixerModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Menu {
                ForEach(model.inputs) { device in
                    Toggle(device.name, isOn: Binding(get: { device.id == model.input?.id }, set: { _ in model.selectInput(device) }))
                }
            } label: {
                Text((model.input?.name ?? "No microphone").shortened(to: model.look.size == .compact ? 30 : 38))
            }
            .menuStyle(.borderlessButton)
            .tint(.primary)
            .fixedSize()
            .accessibilityLabel("Microphone")
            .accessibilityValue(model.input?.name ?? "No microphone")

            HStack(spacing: 8) {
                MuteButton(muted: model.inputMuted, level: 1, name: "microphone", symbols: ("mic.fill", "mic.slash.fill"), action: model.toggleInputMute)
                    .disabled(model.input?.canMute != true)
                if let volume = model.inputVolume {
                    Slider(value: Binding(get: { volume }, set: model.setInputVolume), in: 0...1)
                        .controlSize(.small)
                        .opacity(model.inputMuted ? 0.5 : 1)
                        .accessibilityLabel("Microphone level")
                    Percent(value: volume)
                } else {
                    Text("This microphone has no level control").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct DeviceRow: View {
    @Environment(MixerModel.self) private var model
    @State private var hovering = false
    let device: AudioDevice
    /// Whether the other devices are showing. Nil on a row that does not open them.
    var isOpen: Bool?
    let action: () -> Void

    var body: some View {
        let selected = device.id == model.device?.id
        let battery = device.bluetoothAddress.flatMap { model.headphones[$0]?.summary }
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: device.symbol)
                        .font(.system(size: 12))
                        .foregroundStyle(selected ? .white : .primary)
                        .frame(width: 26, height: 26)
                        .background(selected ? model.look.accent.color : Color.primary.opacity(0.12), in: Circle())
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 4) {
                            Text(device.name).lineLimit(1).truncationMode(.middle)
                            if let isOpen {
                                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(isOpen ? 180 : 0))
                            }
                        }
                        if let battery { Text(battery).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityHint(isOpen.map { $0 ? "Hides the other outputs" : "Shows the other outputs" } ?? "")
            if device.isAirPods, selected {
                Button("Modes…") { model.open(.headphones) }
                    .controlSize(.small)
                    .help("Noise control and Conversation Awareness, in System Settings")
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(Color.primary.opacity(hovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovering = $0 }
    }
}

private struct AppList: View {
    @Environment(MixerModel.self) private var model
    @Binding var equalized: String?

    var body: some View {
        VStack(spacing: 14) {
            if model.visibleApps.count < 2 {
                Text("Apps show up here when they play sound.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.top, 14)
            }
            let rows = VStack(spacing: 12) { ForEach(model.visibleApps) { AppRow(app: $0, equalized: $equalized) } }.padding(model.look.size.margin)
            // MenuBarExtra sizes to its content, and a bare ScrollView has none.
            if model.visibleApps.count > 7 {
                ScrollViewReader { proxy in
                    ScrollView { rows }.frame(height: 400).onChange(of: equalized) { _, id in
                        // Once the panel is there, bring it into view.
                        if let id { DispatchQueue.main.async { proxy.scrollTo(id) } }
                    }
                }
            } else { rows }
        }
    }
}

private struct AppRow: View {
    @Environment(MixerModel.self) private var model
    let app: MixerApp
    @Binding var equalized: String?

    var body: some View {
        let setting = model.setting(for: app), isOpen = equalized == app.id
        HStack(alignment: .top, spacing: 8) {
            AppMuteButton(app: app, muted: setting.muted).padding(.top, 5)

            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(app.identity.name).lineLimit(1)
                    Spacer()
                    if !setting.isNeutral {
                        Button { model.reset(app) } label: { Image(systemName: "arrow.counterclockwise").contentShape(Rectangle()) }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .help("Reset \(app.identity.name)")
                            .accessibilityLabel("Reset \(app.identity.name)")
                    }
                    Button { equalized = isOpen ? nil : app.id } label: {
                        Image(systemName: "slider.vertical.3").contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(isOpen || !setting.equalizer.isFlat ? model.look.accent.color : .primary)
                    .help("Equalizer")
                    .accessibilityLabel("Equalizer for \(app.identity.name)")
                    .accessibilityValue(setting.equalizer.isFlat ? "Flat" : "On")
                    AppOutputMenu(app: app)
                }
                HStack(spacing: 6) {
                    LiveSlider(app: app, setting: setting)
                    Percent(value: setting.volume)
                }
                if isOpen { EqualizerPanel(app: app) }
                if let error = app.error { Text(error).font(.caption).foregroundStyle(.red) }
            }
        }
        .disabled(model.permission == .denied || model.permission == .notDetermined)
    }
}

/// The app's icon, which mutes the app when clicked. A muted app loses its colour and gets a red badge.
private struct AppMuteButton: View {
    @Environment(MixerModel.self) private var model
    @State private var hovering = false
    let app: MixerApp
    let muted: Bool

    var body: some View {
        let action = "\(muted ? "Unmute" : "Mute") \(app.identity.name)"
        Button { model.toggleMute(app) } label: {
            Group {
                if let icon = model.icon(for: app) { Image(nsImage: icon).resizable() }
                else { Image(systemName: "speaker.wave.2.circle.fill").resizable().foregroundStyle(.secondary) }
            }
            .frame(width: 32, height: 32)
            .grayscale(muted ? 1 : 0)
            .opacity(muted || !app.isPlaying ? 0.5 : 1)
            .overlay(alignment: .bottomTrailing) {
                // Pointing at the icon hints at what a click does.
                if muted || hovering {
                    Image(systemName: "speaker.slash.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 16, height: 16)
                        .background(muted ? Color.red : .gray, in: Circle())
                        .offset(x: 3, y: 3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(action)
        .accessibilityLabel(action)
    }
}

/// Reads the moving bars on its own, so the rest of the row is not redrawn with them.
private struct LiveSlider: View {
    @Environment(MixerModel.self) private var model
    let app: MixerApp
    let setting: AppSetting

    var body: some View {
        SpectrumSlider(volume: Binding(get: { setting.volume }, set: { model.setVolume($0, for: app) }),
                       muted: setting.muted, bands: model.look.slider == .bars ? model.meters[app.id] : nil,
                       color: model.look.accent.color, name: app.identity.name)
    }
}

/// Reports when its window comes on screen or leaves it, which `onAppear` does not do for a menu bar window, and keeps
/// the window centred under the menu bar icon. macOS would put it to the right of the icon or to the left, depending
/// on where it fits, so it would jump across when its width changes.
private struct WindowVisibility: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    final class Probe: NSView {
        var onChange: (@MainActor (Bool) -> Void)?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return report(false) }
            func on(_ name: Notification.Name, _ handler: @escaping @MainActor (Probe) -> Void) {
                // No queue, so that a move is corrected before it is drawn. Windows post these on the main thread.
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { if let self { handler(self) } }
                })
            }
            on(NSWindow.didChangeOcclusionStateNotification) { $0.report($0.window?.occlusionState.contains(.visible) == true) }
            on(NSWindow.didMoveNotification) { $0.centre() }
            on(NSWindow.didResizeNotification) { $0.centre() }
            centre()
            report(window.occlusionState.contains(.visible))
        }

        private func centre() {
            guard let window, let screen = window.screen else { return }
            // There is one icon for each screen.
            let icons = NSApp.windows.filter { $0.className == "NSStatusBarWindow" && $0.isVisible }
            guard let icon = icons.first(where: { $0.screen == screen }) else { return }
            let area = screen.visibleFrame.insetBy(dx: 8, dy: 0), width = window.frame.width
            let x = max(min(icon.frame.midX - width / 2, area.maxX - width), area.minX).rounded()
            if abs(window.frame.minX - x) > 0.5 { window.setFrameOrigin(NSPoint(x: x, y: window.frame.minY)) }
        }

        /// Not during a view update, where changing the model is not allowed.
        private func report(_ visible: Bool) {
            DispatchQueue.main.async { [onChange] in onChange?(visible) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.onChange = onChange
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) { probe.onChange = onChange }
}

private extension String {
    /// Menus size to their label, and a long name would push the row out of the window.
    func shortened(to length: Int) -> String { count > length ? prefix(length - 1) + "…" : self }
}

private struct AppOutputMenu: View {
    @Environment(MixerModel.self) private var model
    let app: MixerApp

    var body: some View {
        let chosen = model.setting(for: app).output
        let device = model.devices.first { $0.uid == chosen }
        Menu {
            choice("Same as main output", nil)
            Divider()
            ForEach(model.devices) { choice($0.name, $0.uid) }
            if let chosen, device == nil { choice("Not connected", chosen) }
        } label: {
            if chosen == nil {
                Image(systemName: "hifispeaker")
            } else {
                let name = device?.name ?? "Not connected"
                Text(name.shortened(to: model.look.size == .compact ? 13 : 18))
            }
        }
        .menuStyle(.borderlessButton)
        .tint(.primary)
        .controlSize(.small)
        .fixedSize()
        .help("Choose where \(app.identity.name) plays")
        .accessibilityLabel("Output for \(app.identity.name)")
        .accessibilityValue(chosen == nil ? "Same as main output" : device?.name ?? "Not connected")
    }

    private func choice(_ title: String, _ uid: String?) -> some View {
        Toggle(title, isOn: Binding(get: { model.setting(for: app).output == uid }, set: { _ in model.setOutput(uid, for: app) }))
    }
}

private struct PermissionNotice: View {
    @Environment(MixerModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Allow system audio access").font(.headline)
            Text("macOS counts changing another app’s volume as recording its sound. Faders never stores or sends audio.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.permission == .notDetermined {
                Button("Allow…", action: model.requestPermission)
            } else {
                Text("Turn on Faders under System Audio Recording Only.").font(.callout)
                Button("Open System Settings", action: { model.open(.audioCapture) })
            }
        }
    }
}

private struct MuteButton: View {
    let muted: Bool
    let level: Double
    let name: String
    var symbols = ("speaker.wave.3.fill", "speaker.slash.fill")
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: muted ? symbols.1 : symbols.0, variableValue: muted ? 1 : min(level, 1))
                .foregroundStyle(muted ? .red : .primary)
                .frame(width: 22, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(muted ? "Unmute \(name)" : "Mute \(name)")
    }
}

private struct Percent: View {
    let value: Double
    var body: some View {
        Text("\(Int((value * 100).rounded()))%")
            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            .frame(width: 33, alignment: .trailing)
    }
}
