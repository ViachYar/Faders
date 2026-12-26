import Foundation

/// Decides which apps are worth a row in the menu.
///
/// Many apps hold an audio connection or play a single ping, so a row lasts only a little longer than the sound. It
/// stays for good if the user has changed the app's level, since otherwise there would be no way to change it back. After that
/// it lingers too, so the row does not vanish under the mouse while a slider passes its normal place.
struct Roster {
    static let linger = 60.0
    private var lastPlayed: [String: Double] = [:]

    /// `now` is in seconds on any steady clock.
    mutating func rows(for apps: [MixerApp], isAdjusted: (String) -> Bool, now: Double) -> [MixerApp] {
        for app in apps where app.isPlaying || isAdjusted(app.id) { lastPlayed[app.id] = now }
        lastPlayed = lastPlayed.filter { now - $0.value < Self.linger }

        let system = AppIdentity.systemSounds
        let listed = apps
            .compactMap { app -> MixerApp? in
                guard app.id != system.id else { return nil }
                var app = app
                if lastPlayed[app.id] != nil || isAdjusted(app.id) { app.isHidden = false } else if !app.isHidden { return nil }
                return app
            }
            .sorted { $0.identity.name.localizedStandardCompare($1.identity.name) == .orderedAscending }
        // Always there and always last: alerts are too short to catch while they play.
        var last = apps.first { $0.id == system.id } ?? MixerApp(identity: system, isPlaying: false, error: nil)
        last.isHidden = false
        return listed + [last]
    }
}
