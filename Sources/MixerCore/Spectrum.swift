import Accelerate
import Foundation

/// Splits sound into bands from low to high, each from 0 (nothing) to 1 (loud).
///
/// Not thread safe: it reuses its buffers.
final class SpectrumAnalyzer {
    static let bandCount = 40
    static let size = 2048 // 43 ms at 48 kHz
    private static let lowest = 50.0, highest = 16_000.0
    /// Loudness range a bar covers, in dB. Loud music just reaches the top.
    private static let floor: Float = -60, ceiling: Float = -26
    /// Music has much less energy in the highs, so without this the right half would barely move.
    private static let tiltPerOctave: Float = 3.5

    private let log2Size = vDSP_Length(11)
    private let setup: FFTSetup
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
    private var windowed = [Float](repeating: 0, count: size)
    private var real = [Float](repeating: 0, count: size / 2)
    private var imaginary = [Float](repeating: 0, count: size / 2)
    private var magnitudes = [Float](repeating: 0, count: size / 2)

    init() { setup = vDSP_create_fftsetup(log2Size, FFTRadix(kFFTRadix2))! }
    deinit { vDSP_destroy_fftsetup(setup) }

    /// Centre of a band in Hz.
    static func frequency(ofBand band: Double) -> Double { lowest * pow(highest / lowest, band / Double(bandCount - 1)) }

    /// `samples` must hold `size` values.
    func bands(of samples: [Float], rate: Double) -> [Float] {
        precondition(samples.count == Self.size)
        vDSP.multiply(samples, window, result: &windowed)
        real.withUnsafeMutableBufferPointer { re in
            imaginary.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                windowed.withUnsafeBytes {
                    vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(Self.size / 2))
                }
                vDSP_fft_zrip(setup, &split, 1, log2Size, FFTDirection(FFT_FORWARD))
                im[0] = 0 // holds the highest frequency, not part of the lowest
                vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(Self.size / 2))
            }
        }
        let scale = 2 / Float(Self.size) // makes a full-scale tone 1
        let binWidth = rate / Double(Self.size)
        return (0..<Self.bandCount).map { band in
            let frequency = Self.frequency(ofBand: Double(band))
            let low = Self.frequency(ofBand: Double(band) - 0.5) / binWidth, high = Self.frequency(ofBand: Double(band) + 0.5) / binWidth
            guard high < Double(magnitudes.count - 1) else { return 0 } // above what this sample rate holds
            // Low bands are narrower than one step of the transform, so read between the steps.
            var peak = max(magnitude(at: low), magnitude(at: high))
            for bin in stride(from: Int(low.rounded(.up)), through: Int(high), by: 1) { peak = max(peak, magnitudes[bin]) }
            guard peak > 0 else { return 0 }
            let decibels = 20 * log10(peak * scale) + Self.tiltPerOctave * Float(log2(frequency / 1000))
            return min(max((decibels - Self.floor) / (Self.ceiling - Self.floor), 0), 1)
        }
    }

    /// How many samples to average into one, so that devices running above 48 kHz still resolve the bass.
    static func reduction(for rate: Double) -> Int { min(max(Int(rate / 48000), 1), 4) }

    /// `samples` must hold `size` times the reduction for `rate`.
    func bands(ofFull samples: [Float], rate: Double) -> [Float] {
        let step = Self.reduction(for: rate)
        guard step > 1 else { return bands(of: samples, rate: rate) }
        let reduced = (0..<Self.size).map { i in samples[i * step..<(i + 1) * step].reduce(0, +) / Float(step) }
        return bands(of: reduced, rate: rate / Double(step))
    }

    private func magnitude(at position: Double) -> Float {
        let bin = Int(position), part = Float(position - Double(bin))
        return magnitudes[bin] * (1 - part) + magnitudes[bin + 1] * part
    }
}

/// What an app sounds like at one moment, before its slider.
public struct AppLevel: Sendable {
    public let peak: Float
    /// From low to high, each 0 to 1.
    public let bands: [Float]
}
