import MixerCore
import SwiftUI

/// A volume slider whose track is the app's sound: low notes on the left, high on the right.
///
/// Bars up to the handle are coloured, and orange past 100%. With no sound they shrink to a row of dots. Without
/// `bands` it is a plain line.
struct SpectrumSlider: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Binding var volume: Double
    let muted: Bool
    let bands: [Float]?
    let color: Color
    let name: String

    private static let handle = 5.0
    private var range: ClosedRange<Double> { 0...AppSetting.maxVolume }

    var body: some View {
        GeometryReader { area in
            let travel = area.size.width - Self.handle
            Canvas { context, size in draw(in: context, size: size, travel: travel) }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    set((drag.location.x - Self.handle / 2) / travel * AppSetting.maxVolume)
                })
        }
        .frame(height: 24)
        .opacity(isEnabled ? 1 : 0.4)
        // Only reached with Tab, so clicking draws no focus ring.
        .focusable(interactions: .activate)
        .onMoveCommand { direction in
            switch direction {
            // To the next whole 5%, so 100% is never stepped over.
            case .left, .down: set(((volume * 20 - 0.01).rounded(.up) - 1) / 20)
            case .right, .up: set(((volume * 20 + 0.01).rounded(.down) + 1) / 20)
            default: break
            }
        }
        .accessibilityRepresentation {
            Slider(value: $volume, in: range, step: 0.05) { Text("\(name) volume") }
                .accessibilityValue("\(Int((volume * 100).rounded())) percent")
        }
    }

    private func set(_ value: Double) { volume = min(max(value, range.lowerBound), range.upperBound) }

    /// A narrow window has fewer bars than there are bands, so each shows the loudest of its share.
    private func level(ofBar bar: Int, of count: Int) -> Double {
        guard let bands, !bands.isEmpty else { return 0 }
        let from = bar * bands.count / count, to = max((bar + 1) * bands.count / count, from + 1)
        return Double(bands[from..<min(to, bands.count)].max() ?? 0)
    }

    private func draw(in context: GraphicsContext, size: CGSize, travel: Double) {
        let position = Self.handle / 2 + travel * volume / AppSetting.maxVolume
        let full = Self.handle / 2 + travel / AppSetting.maxVolume // where 100% is
        func shade(at x: Double) -> Color {
            x > position ? .primary.opacity(0.2) : muted ? .secondary : x > full ? .orange : color
        }
        let count = Int(size.width / 5), step = size.width / Double(count), width = step * 0.6
        if bands == nil {
            let track = Path(roundedRect: CGRect(x: 0, y: size.height / 2 - 2, width: size.width, height: 4), cornerRadius: 2)
            var line = context
            line.clip(to: track)
            for (from, to) in [(0, min(position, full)), (full, max(position, full)), (position, size.width)] where to > from {
                line.fill(Path(CGRect(x: from, y: 0, width: to - from, height: size.height)), with: .color(shade(at: (from + to) / 2)))
            }
        }
        for i in 0..<(bands == nil ? 0 : count) {
            let x = (Double(i) + 0.5) * step
            // Leave out the bars behind the handle, so it stays readable next to tall ones.
            guard abs(x - position) > (Self.handle + width) / 2 + 1 else { continue }
            let level = reduceMotion ? 0 : level(ofBar: i, of: count)
            let height = width + (size.height - width) * level
            let bar = Path(roundedRect: CGRect(x: x - width / 2, y: (size.height - height) / 2, width: width, height: height), cornerRadius: width / 2)
            context.fill(bar, with: .color(shade(at: x)))
        }
        let knob = CGRect(x: position - Self.handle / 2, y: 0, width: Self.handle, height: size.height)
        context.fill(Path(roundedRect: knob, cornerRadius: Self.handle / 2), with: .color(muted ? .secondary : volume > 1 ? .orange : .primary))
    }
}
