import SwiftUI

/// Takes the place of the mixer inside the same window, since a menu bar app has no settings window to look for.
struct SettingsPage: View {
    @Environment(MixerModel.self) private var model
    let close: () -> Void

    var body: some View {
        @Bindable var look = model.look
        VStack(alignment: .leading, spacing: 0) {
            Button(action: close) {
                Label("Settings", systemImage: "chevron.left").font(.headline).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to the mixer")
            .padding(look.size.margin)
            Divider()

            VStack(alignment: .leading, spacing: 12) {
                row("Color") {
                    HStack(spacing: 7) {
                        ForEach(Look.Accent.allCases, id: \.self) { accent in
                            Button { look.accent = accent } label: {
                                Circle().fill(accent.color).frame(width: 16, height: 16)
                                    .padding(3)
                                    .overlay { if look.accent == accent { Circle().strokeBorder(.primary, lineWidth: 1.5) } }
                            }
                            .buttonStyle(.plain)
                            .help(accent.name)
                            .accessibilityLabel(accent.name)
                            .accessibilityAddTraits(look.accent == accent ? .isSelected : [])
                        }
                    }
                }
                row("Sliders") {
                    Picker("Sliders", selection: $look.slider) { ForEach(Look.Slider.allCases, id: \.self) { Text($0.name) } }
                }
                row("Window") {
                    Picker("Window", selection: $look.size) { ForEach(Look.Size.allCases, id: \.self) { Text($0.name) } }
                }
                row("Menu bar icon") {
                    Picker("Menu bar icon", selection: $look.icon) {
                        ForEach(Look.Icon.allCases, id: \.self) { Image(systemName: $0.rawValue).accessibilityLabel($0.name) }
                    }
                }
                toggle("Show microphone", $look.showsMicrophone)
            }
            .padding(look.size.margin)
            Divider()

            VStack(alignment: .leading, spacing: 12) {
                toggle("Open at login", Binding(get: { model.launchesAtLogin }, set: model.setLaunchesAtLogin))
                VStack(alignment: .leading, spacing: 2) {
                    toggle("Shortcuts for the app in front", Binding(get: { model.shortcutsOn }, set: { model.setShortcuts(on: $0) }))
                    Text("⌃⌥⌘↑ louder, ⌃⌥⌘↓ quieter, ⌃⌥⌘M mute").font(.caption).foregroundStyle(.secondary)
                }
                Button("macOS Sound Settings…") { model.open(.sound) }.controlSize(.small)
            }
            .padding(look.size.margin)
        }
    }

    private func row(_ title: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 8)
            control().pickerStyle(.segmented).labelsHidden().fixedSize()
        }
    }

    private func toggle(_ title: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) { Text(title).frame(maxWidth: .infinity, alignment: .leading) }
            .toggleStyle(.switch).controlSize(.mini)
    }
}
