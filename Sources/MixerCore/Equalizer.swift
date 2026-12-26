import Foundation
import RenderCore

/// Five bands from low to high, in dB. All zero is flat, which leaves the sound as it is.
public struct Equalizer: Equatable, Sendable {
    public static let bandNames = ["60", "250", "1k", "4k", "12k"]
    public static let range = -10.0...10.0
    public static let flat = Equalizer([0, 0, 0, 0, 0])
    public static let presets: [(name: String, equalizer: Equalizer)] = [
        ("Flat", .flat),
        ("More bass", Equalizer([6, 3, 0, 0, 0])),
        ("Less bass", Equalizer([-7, -3, 0, 0, 0])),
        ("Clear voice", Equalizer([-6, -2, 2, 4, 0])),
        ("More treble", Equalizer([0, 0, 0, 3, 6])),
        ("Softer treble", Equalizer([0, 0, 0, -3, -6])),
    ]

    public private(set) var gains: [Double]

    /// Fills in missing bands with 0 and keeps every gain in range.
    public init(_ gains: [Double]) {
        self.gains = (0..<Int(FR_BANDS)).map { i in
            guard i < gains.count, gains[i].isFinite else { return 0 }
            return min(max(gains[i], Self.range.lowerBound), Self.range.upperBound)
        }
    }

    public func setting(_ gain: Double, band: Int) -> Equalizer {
        var gains = gains
        gains[band] = gain
        return Equalizer(gains)
    }

    public var isFlat: Bool { gains.allSatisfy { $0 == 0 } }
}
