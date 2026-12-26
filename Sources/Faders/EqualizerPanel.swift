import MixerCore
import SwiftUI

/// Opens under an app's row.
struct EqualizerPanel: View {
    @Environment(MixerModel.self) private var model
    let app: MixerApp

    var body: some View {
        let equalizer = model.setting(for: app).equalizer
        VStack(alignment: .leading, spacing: 6) {
            Menu {
                ForEach(Equalizer.presets, id: \.name) { preset in
                    Toggle(preset.name, isOn: Binding(get: { equalizer == preset.equalizer }, set: { _ in model.setEqualizer(preset.equalizer, for: app) }))
                }
            } label: {
                Text(Equalizer.presets.first { $0.equalizer == equalizer }?.name ?? "Custom")
            }
            .menuStyle(.borderlessButton)
            .tint(.primary)
            .controlSize(.small)
            .fixedSize()
            .accessibilityLabel("Equalizer preset for \(app.identity.name)")

            HStack(spacing: 0) {
                ForEach(Equalizer.bandNames.indices, id: \.self) { band in
                    VStack(spacing: 3) {
                        BandFader(gain: Binding(get: { equalizer.gains[band] },
                                                set: { model.setEqualizer(equalizer.setting($0, band: band), for: app) }),
                                  color: model.look.accent.color, name: "\(Equalizer.bandNames[band]) hertz")
                        Text(Equalizer.bandNames[band]).font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(8)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .padding(.top, 4)
    }
}

/// A small upright fader with 0 dB in the middle. Double-click puts it back there.
private struct BandFader: View {
    @Binding var gain: Double
    let color: Color
    let name: String

    private static let height = 64.0, knob = 6.0

    var body: some View {
        let limit = Equalizer.range.upperBound, travel = Self.height - Self.knob
        let y = Self.knob / 2 + travel * (1 - (gain / limit + 1) / 2)
        Canvas { context, size in
            let middle = size.height / 2, x = size.width / 2
            context.fill(Path(roundedRect: CGRect(x: x - 1.5, y: 0, width: 3, height: size.height), cornerRadius: 1.5), with: .color(.primary.opacity(0.15)))
            context.fill(Path(CGRect(x: x - 5, y: middle - 0.5, width: 10, height: 1)), with: .color(.primary.opacity(0.3)))
            context.fill(Path(CGRect(x: x - 1.5, y: min(y, middle), width: 3, height: abs(y - middle))), with: .color(color))
            context.fill(Path(roundedRect: CGRect(x: x - 8, y: y - Self.knob / 2, width: 16, height: Self.knob), cornerRadius: Self.knob / 2), with: .color(.primary))
        }
        .frame(width: 30, height: Self.height)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
            set((1 - (drag.location.y - Self.knob / 2) / travel * 2) * limit)
        })
        .simultaneousGesture(TapGesture(count: 2).onEnded { gain = 0 })
        .focusable(interactions: .activate)
        .onMoveCommand { direction in
            switch direction {
            case .up: set(gain.rounded() + 1)
            case .down: set(gain.rounded() - 1)
            default: break
            }
        }
        .help(String(format: "%+.0f dB", gain))
        .accessibilityRepresentation {
            Slider(value: $gain, in: Equalizer.range, step: 1) { Text(name) }
                .accessibilityValue("\(Int(gain.rounded())) decibels")
        }
    }

    /// Whole dB, so 0 is easy to hit.
    private func set(_ value: Double) { gain = min(max(value.rounded(), Equalizer.range.lowerBound), Equalizer.range.upperBound) }
}
