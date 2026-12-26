import Foundation
import MixerCore
import Observation

/// The moving bars change 30 times a second, so they live apart from the model and only redraw the sliders.
///
/// They run on a clock of their own: readings pause while the engine starts working on an app, and the bars should
/// sink then rather than freeze.
@MainActor
@Observable
final class MeterLevels {
    private var shown: [String: [Float]] = [:]
    @ObservationIgnored private var latest: (levels: [String: AppLevel], at: Date) = ([:], .distantPast)
    @ObservationIgnored private var clock: Timer?

    /// From low to high, each 0 to 1. Empty when the app is silent.
    subscript(id: String) -> [Float] { shown[id] ?? [] }

    func start() {
        guard clock == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.move() }
        }
        RunLoop.main.add(timer, forMode: .common) // also while the mouse is dragging
        clock = timer
    }

    func stop() {
        clock?.invalidate()
        clock = nil
        latest = ([:], .distantPast)
        shown = [:]
    }

    func receive(_ levels: [String: AppLevel]) { if clock != nil { latest = (levels, .now) } }

    private func move() {
        let levels = Date.now.timeIntervalSince(latest.at) < 0.15 ? latest.levels : [:]
        var next: [String: [Float]] = [:]
        for id in Set(shown.keys).union(levels.keys) {
            let old = shown[id] ?? [], new = levels[id]?.bands ?? []
            let bars = (0..<max(old.count, new.count)).map { i -> Float in
                let from = i < old.count ? old[i] : 0, to = i < new.count ? new[i] : 0
                // Jumps up quickly and sinks slowly, which reads as movement rather than flicker.
                let value = from + (to - from) * (to > from ? 0.6 : 0.18)
                return value < 0.005 ? 0 : value
            }
            if bars.contains(where: { $0 > 0 }) { next[id] = bars }
        }
        if next != shown { shown = next }
    }
}
