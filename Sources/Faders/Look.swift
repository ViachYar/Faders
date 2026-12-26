import Foundation
import Observation
import SwiftUI

/// What the user has chosen about how Faders looks.
@MainActor
@Observable
final class Look {
    enum Accent: String, CaseIterable {
        // No orange or red, which mean boosted and muted.
        case system, indigo, purple, pink, green, teal

        var color: Color {
            switch self {
            case .system: .accentColor
            case .indigo: .indigo
            case .purple: .purple
            case .pink: .pink
            case .green: .green
            case .teal: .teal
            }
        }
        var name: String { self == .system ? "Same as macOS" : rawValue.capitalized }
    }

    enum Slider: String, CaseIterable {
        case bars, line
        var name: String { self == .bars ? "Live bars" : "Plain" }
    }

    enum Size: String, CaseIterable {
        case compact, wide
        var name: String { rawValue.capitalized }
        var width: CGFloat { self == .compact ? 280 : 340 }
        var margin: CGFloat { self == .compact ? 12 : 14 }
    }

    enum Icon: String, CaseIterable {
        case faders = "slider.vertical.3", speaker = "speaker.wave.2.fill", wave = "waveform"
        var name: String {
            switch self {
            case .faders: "Faders"
            case .speaker: "Speaker"
            case .wave: "Wave"
            }
        }
    }

    var accent: Accent { didSet { save(accent.rawValue, "lookAccent") } }
    var slider: Slider { didSet { save(slider.rawValue, "lookSlider") } }
    var size: Size { didSet { save(size.rawValue, "lookSize") } }
    var icon: Icon { didSet { save(icon.rawValue, "lookIcon") } }
    var showsMicrophone: Bool { didSet { save(showsMicrophone, "lookMicrophone") } }

    @ObservationIgnored private let defaults: UserDefaults?

    /// Without `defaults` nothing is read or saved.
    init(defaults: UserDefaults?) {
        self.defaults = defaults
        func saved<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            defaults?.string(forKey: key).flatMap(T.init) ?? fallback
        }
        accent = saved("lookAccent", .system)
        slider = saved("lookSlider", .bars)
        size = saved("lookSize", .compact)
        icon = saved("lookIcon", .faders)
        showsMicrophone = defaults?.object(forKey: "lookMicrophone") as? Bool ?? true
    }

    private func save(_ value: Any, _ key: String) { defaults?.set(value, forKey: key) }
}
