import Foundation

/// Finds apps that hold an audio connection open without making any sound, so they need no row in the menu.
struct SilenceTracker {
    static let patience = 3.0
    static let threshold: Float = 0.0001 // -80 dB
    private(set) var silent: Set<String> = []
    private var quietSince: [String: Double] = [:]

    /// Returns true when an app thought to be silent has just been heard. `now` is in seconds on any steady clock.
    mutating func hear(_ peaks: [String: Float], now: Double) -> Bool {
        var woke = false
        quietSince = quietSince.filter { peaks[$0.key] != nil }
        for (id, peak) in peaks {
            if peak > Self.threshold {
                quietSince[id] = nil
                if silent.remove(id) != nil { woke = true }
            } else if quietSince[id] == nil {
                quietSince[id] = now
            }
        }
        return woke
    }

    /// Call when listening ends. Judging only now keeps rows from vanishing while the menu is open.
    mutating func finish(now: Double) {
        silent.formUnion(quietSince.filter { now - $0.value >= Self.patience }.keys)
        quietSince = [:]
    }

    /// An app that stops and starts again gets a fresh chance.
    mutating func keep(playing: Set<String>) { silent.formIntersection(playing) }
}
