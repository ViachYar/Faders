import Foundation

public struct AppSetting: Codable, Equatable, Sendable {
    /// Slider position: 0 is silent, 1 leaves the app untouched, `maxVolume` is the most boost.
    public var volume: Double
    public var muted: Bool
    /// UID of the device this app plays on, or nil to follow the main output.
    public var output: String?
    public var equalizer = Equalizer.flat

    /// Only read from the first version's settings, which had no equalizer. `LevelStore` does the saving now.
    private enum CodingKeys: CodingKey { case volume, muted, output }

    public static let maxVolume = 1.5
    public static let neutral = AppSetting(volume: 1, muted: false)

    public init(volume: Double, muted: Bool, output: String? = nil, equalizer: Equalizer = .flat) {
        self.volume = volume.isFinite ? min(max(volume, 0), Self.maxVolume) : 1
        self.muted = muted
        self.output = output
        self.equalizer = equalizer
    }

    /// Squared, because loudness is not perceived linearly. 150% comes out at about +7 dB.
    public var gain: Float { muted ? 0 : Float(volume * volume) }
    public var isNeutral: Bool { !muted && output == nil && equalizer.isFlat && abs(volume - 1) < 0.005 }
}
