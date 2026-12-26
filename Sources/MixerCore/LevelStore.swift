import Foundation

/// The outputs at hand, which decide the device an app's level belongs to.
public struct Outputs: Equatable, Sendable {
    /// UID of the main output.
    public var main: String?
    /// UIDs of every connected output.
    public var connected: Set<String>

    public init(main: String?, connected: Set<String>) {
        self.main = main
        self.connected = connected
    }
}

/// What the user has set for each app, remembered separately for every output device.
public struct LevelStore: Codable, Equatable, Sendable {
    struct Level: Codable, Equatable, Sendable {
        var volume = 1.0, muted = false
        /// Nil when flat, and in settings saved before there was an equalizer.
        var equalizer: [Double]?
    }

    struct Entry: Codable, Equatable, Sendable {
        /// UID of the device the app always plays on, or nil to follow the main output.
        var output: String?
        var byDevice: [String: Level] = [:]
        /// Used on a device the app has not been set on yet, so a quiet app does not turn loud there.
        var last = Level()

        /// While its own device is unplugged, an app plays on the main output, so it takes that level.
        func device(_ outputs: Outputs) -> String? { output.flatMap { outputs.connected.contains($0) ? $0 : nil } ?? outputs.main }

        func level(_ outputs: Outputs) -> Level { device(outputs).flatMap { byDevice[$0] } ?? last }
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    /// Takes over settings from before levels were kept per device.
    public init(migrating old: [String: AppSetting]) {
        entries = old.mapValues { Entry(output: $0.output, last: Level(volume: $0.volume, muted: $0.muted, equalizer: $0.equalizer.isFlat ? nil : $0.equalizer.gains)) }
    }

    public func setting(for app: String, on outputs: Outputs) -> AppSetting {
        guard let entry = entries[app] else { return .neutral }
        let level = entry.level(outputs)
        return AppSetting(volume: level.volume, muted: level.muted, output: entry.output, equalizer: Equalizer(level.equalizer ?? []))
    }

    /// Settings of every app that is not at 100% on the main output.
    public func settings(on outputs: Outputs) -> [String: AppSetting] {
        entries.keys.reduce(into: [:]) { result, app in
            let setting = setting(for: app, on: outputs)
            if !setting.isNeutral { result[app] = setting }
        }
    }

    /// Gives each app its own level on the device it now plays on, so later changes elsewhere cannot alter it.
    public mutating func remember(on outputs: Outputs) {
        for (app, entry) in entries {
            if let device = entry.device(outputs), entry.byDevice[device] == nil { entries[app]?.byDevice[device] = entry.last }
        }
    }

    public mutating func setLevel(volume: Double, muted: Bool, for app: String, on outputs: Outputs) {
        change(app, on: outputs) { $0.volume = volume; $0.muted = muted }
    }

    public mutating func setEqualizer(_ equalizer: Equalizer, for app: String, on outputs: Outputs) {
        change(app, on: outputs) { $0.equalizer = equalizer.isFlat ? nil : equalizer.gains }
    }

    private mutating func change(_ app: String, on outputs: Outputs, _ edit: (inout Level) -> Void) {
        var entry = entries[app] ?? Entry()
        var level = entry.level(outputs)
        edit(&level)
        entry.last = level
        if let device = entry.device(outputs) { entry.byDevice[device] = level }
        entries[app] = entry
    }

    public mutating func setOutput(_ uid: String?, for app: String, on outputs: Outputs) {
        entries[app, default: Entry()].output = uid
        remember(on: outputs)
    }

    /// Back to 100%, flat and on the main output. Levels on other devices stay.
    public mutating func reset(_ app: String, on outputs: Outputs) {
        guard entries[app] != nil else { return }
        change(app, on: outputs) { $0 = Level() }
        entries[app]?.output = nil
        change(app, on: outputs) { $0 = Level() }
    }
}
