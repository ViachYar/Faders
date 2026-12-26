// Fast checks that need no audio hardware or permission. Run with `swift run faders-checks`.
import CoreAudio
import Foundation
@testable import MixerCore
import RenderCore

var failures = 0
func expect(_ ok: Bool, _ name: String) {
    print("\(ok ? "PASS" : "FAIL")  \(name)")
    if !ok { failures += 1 }
}

/// Runs the renderer over constant-valued stereo input and returns every output buffer.
func render(gain: Float, level: Float, frames: Int = 4800, outputs: [Int] = [2], micFirst: Bool = false, right: Float? = nil, pair: (UInt32, UInt32) = (0, 1)) -> [[Float]] {
    let r = fr_create(48000, gain, pair.0, pair.1)!
    defer { fr_destroy(r) }
    let input = AudioBufferList.allocate(maximumBuffers: micFirst ? 2 : 1)
    let output = AudioBufferList.allocate(maximumBuffers: outputs.count)
    defer { free(input.unsafeMutablePointer); free(output.unsafeMutablePointer) }
    func buffer(_ channels: Int, _ fill: (Int) -> Float) -> AudioBuffer {
        let p = UnsafeMutablePointer<Float>.allocate(capacity: frames * channels)
        for i in 0..<frames * channels { p[i] = fill(i % channels) }
        return AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(frames * channels * 4), mData: p)
    }
    if micFirst { input[0] = buffer(1) { _ in 0.9 } }
    input[input.count - 1] = buffer(2) { $0 == 0 ? level : (right ?? level) }
    for (i, c) in outputs.enumerated() { output[i] = buffer(c) { _ in 7 } } // junk that must be overwritten
    fr_render(r, input.unsafePointer, output.unsafeMutablePointer)
    let result = output.map { Array(UnsafeBufferPointer(start: $0.mData!.assumingMemoryBound(to: Float.self), count: Int($0.mDataByteSize) / 4)) }
    for b in input { b.mData?.deallocate() }
    for b in output { b.mData?.deallocate() }
    return result
}
func near(_ a: Float, _ b: Float) -> Bool { abs(a - b) < 0.001 }

let half = render(gain: 0.5, level: 0.4)[0]
expect(near(half.last!, 0.2), "gain is applied")
expect(abs(half[0]) < 0.01, "starts from silence")
expect(zip(half, half.dropFirst(2)).allSatisfy { $1 - $0 < 0.01 }, "fades without jumps")
expect(near(render(gain: 1, level: 0.99)[0].last!, 0.99), "unity gain is not limited")
expect(render(gain: 0, level: 0.9)[0].allSatisfy { $0 == 0 }, "zero gain is exact silence")
let loud = render(gain: 2.25, level: 1)[0]
expect(loud.allSatisfy { abs($0) <= 1 } && loud.last! > 0.95, "boost never exceeds full scale")
expect(near(render(gain: 0.5, level: 0.4, micFirst: true)[0].last!, 0.2), "reads the tap, not the microphone")
let split = render(gain: 1, level: 0.3, outputs: [1, 1], right: 0.6)
expect(near(split[0].last!, 0.3) && near(split[1].last!, 0.6), "non-interleaved output keeps left and right")
expect(near(render(gain: 1, level: 0.2, outputs: [1], right: 0.6)[0].last!, 0.4), "mono output averages both sides")
let same = render(gain: 1, level: 0.2, outputs: [1], right: 0.6, pair: (0, 0))[0]
expect(near(same.last!, 0.4), "left and right on one channel are averaged")
let six = render(gain: 1, level: 0.5, outputs: [6])[0].suffix(6)
expect(near(six.first!, 0.5) && six.dropFirst(2).allSatisfy { $0 == 0 }, "surround output uses the front pair only")
let rear = render(gain: 1, level: 0.5, outputs: [2, 2], right: 0.3, pair: (2, 3))
expect(rear[0].allSatisfy { $0 == 0 } && near(rear[1][rear[1].count - 2], 0.5) && near(rear[1].last!, 0.3), "honours the preferred stereo pair")
let nan = fr_create(.nan, .nan, 0, 1)!
fr_render(nan, nil, nil)
expect(fr_cycle_count(nan) == 1, "survives missing buffers and bad numbers")
fr_destroy(nan)

expect(AppSetting(volume: 1, muted: false).gain == 1, "100% is unity")
expect(AppSetting(volume: 9, muted: false).volume == 1.5 && AppSetting(volume: -1, muted: false).volume == 0, "volume is clamped")
expect(!AppSetting(volume: 1, muted: true).isNeutral && AppSetting(volume: 1.4, muted: true).gain == 0, "muted is silent and not neutral")
expect(AppResolver.outermostApp(in: "/Applications/A.app/Contents/Helpers/B.app/Contents/MacOS/B") == "/Applications/A.app", "helpers belong to the outer app")
expect(AppResolver.outermostApp(in: "/usr/bin/afplay") == nil, "command line tools have no app")

expect(!AppSetting(volume: 1, muted: false, output: "x").isNeutral, "an app with its own output is not neutral")
let saved = try? JSONDecoder().decode(AppSetting.self, from: Data(#"{"volume":0.4,"muted":true}"#.utf8))
expect(saved == AppSetting(volume: 0.4, muted: true), "settings saved by the first version still load")
let bluetooth = Data(#"{"SPBluetoothDataType":[{"device_connected":[{"Buds":{"device_address":"a0:b1:c2:D3:E4:F5","device_batteryLevelLeft":"58%","device_batteryLevelRight":"57%","device_batteryLevelCase":"26%"}},{"Mouse":{"device_address":"00:00:00:00:00:01"}}]}]}"#.utf8)
let info = HeadphoneInfo.parse(bluetooth)
expect(info["A0-B1-C2-D3-E4-F5"]?.summary == "Buds 57%, case 26%", "AirPods battery is read")
expect(info["00-00-00-00-00-01"]?.summary == nil && HeadphoneInfo.parse(Data()).isEmpty, "missing battery data is fine")
expect(HeadphoneInfo(left: 20, right: 90).summary == "Left 20%, right 90%", "uneven buds are shown apart")
func on(_ main: String, _ connected: Set<String> = ["pods", "speakers", "new"]) -> Outputs { Outputs(main: main, connected: connected) }
var store = LevelStore(migrating: ["Music": AppSetting(volume: 0.4, muted: false)])
expect(store.setting(for: "Music", on: on("speakers")).volume == 0.4, "old levels carry over")
store.remember(on: on("speakers"))
store.setLevel(volume: 1.2, muted: false, for: "Music", on: on("pods"))
expect(store.setting(for: "Music", on: on("speakers")).volume == 0.4, "a level carried over is not changed from another device")
store.setLevel(volume: 0.2, muted: false, for: "Music", on: on("pods"))
store.setLevel(volume: 0.8, muted: false, for: "Music", on: on("speakers"))
expect(store.setting(for: "Music", on: on("pods")).volume == 0.2 && store.setting(for: "Music", on: on("speakers")).volume == 0.8, "each device keeps its own level")
expect(store.setting(for: "Music", on: on("new")).volume == 0.8, "a new device starts from the last level")
store.setOutput("pods", for: "Music", on: on("speakers"))
expect(store.setting(for: "Music", on: on("speakers")) == AppSetting(volume: 0.2, muted: false, output: "pods"), "an app moved to a device uses the level for that device")
let unplugged = on("speakers", ["speakers"])
expect(store.setting(for: "Music", on: unplugged) == AppSetting(volume: 0.8, muted: false, output: "pods"), "with that device unplugged it uses the main output's level")
store.setLevel(volume: 1, muted: false, for: "Music", on: unplugged)
expect(store.setting(for: "Music", on: on("speakers")).volume == 0.2, "a change made meanwhile leaves the unplugged device's level alone")
let copy = try! JSONDecoder().decode(LevelStore.self, from: JSONEncoder().encode(store))
expect(copy == store, "levels survive saving")
store.reset("Music", on: on("speakers"))
expect(store.setting(for: "Music", on: on("speakers")).isNeutral && store.settings(on: on("speakers")).isEmpty, "reset goes back to 100%")

/// Level change in dB that the renderer gives a tone, once settled.
func response(_ frequency: Double, _ equalizer: Equalizer, rate: Double = 48000, level: Double = 0.02) -> Double {
    let r = fr_create(rate, 1, 0, 1)!
    defer { fr_destroy(r) }
    for (band, gain) in equalizer.gains.enumerated() { fr_set_band(r, UInt32(band), Float(gain)) }
    let frames = Int(rate)
    var source = (0..<frames * 2).map { Float(level * sin(2 * .pi * frequency * Double($0 / 2) / rate)) }
    var target = [Float](repeating: 0, count: frames * 2)
    source.withUnsafeMutableBytes { s in
        target.withUnsafeMutableBytes { t in
            var input = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(s.count), mData: s.baseAddress))
            var output = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(t.count), mData: t.baseAddress))
            fr_render(r, &input, &output)
        }
    }
    // Average power, since the highest sample can miss the top of a high tone.
    let power = target.suffix(frames).reduce(0.0) { $0 + Double($1 * $1) } / Double(frames)
    return 10 * log10(power / (level * level / 2))
}
for rate in [44100.0, 48000, 96000, 192000] {
    let ok = zip([60.0, 250, 1000, 4000, 12000], 0..<5).allSatisfy { frequency, band in
        [-10.0, 6, 10].allSatisfy { gain in
            let got = response(frequency, Equalizer.flat.setting(gain, band: band), rate: rate)
            return abs(got - gain) < abs(gain) * 0.25
        }
    }
    if !ok {
        for (frequency, band) in zip([60.0, 250, 1000, 4000, 12000], 0..<5) {
            print("      \(Int(frequency)) Hz:", [-10.0, 6, 10].map { String(format: "%+.1f", response(frequency, Equalizer.flat.setting($0, band: band), rate: rate)) })
        }
    }
    expect(ok, "each band changes its own frequency at \(Int(rate)) Hz")
}
expect(abs(response(12000, Equalizer([10, 0, 0, 0, 0]))) < 0.2 && abs(response(40, Equalizer([0, 0, 0, 0, 10]))) < 0.2, "bass and treble leave each other alone")
expect(abs(response(1000, .flat)) < 0.01, "a flat equalizer changes nothing")
expect(abs(response(500, Equalizer([0, 0, 0, 0, 10]), rate: 16000)) < 0.2, "bands above what a call-quality headset can hold are skipped")
expect(response(60, Equalizer([10, 10, 10, 10, 10]), level: 0.9) < 4, "a boosted loud sound is held back")

/// Share of a loud two-tone sound that comes out as something else, by comparing with the best fit of both tones.
func distortion(_ equalizer: Equalizer, gain: Float = 1) -> Double {
    let r = fr_create(48000, gain, 0, 1)!
    defer { fr_destroy(r) }
    for (band, gain) in equalizer.gains.enumerated() { fr_set_band(r, UInt32(band), Float(gain)) }
    fr_reset_fade(r)
    let frames = 96000
    var source = (0..<frames * 2).map { i -> Float in
        let t = 2 * Double.pi * Double(i / 2) / 48000
        return Float(0.7 * sin(60 * t) + 0.25 * sin(1000 * t))
    }
    var target = [Float](repeating: 0, count: frames * 2)
    source.withUnsafeMutableBytes { s in
        target.withUnsafeMutableBytes { t in
            var input = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(s.count), mData: s.baseAddress))
            var output = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(t.count), mData: t.baseAddress))
            fr_render(r, &input, &output)
        }
    }
    let heard = (frames / 2..<frames).map { Double(target[$0 * 2]) } // whole periods of both tones
    var rest = heard
    for frequency in [60.0, 1000] {
        for shift in [0.0, .pi / 2] {
            let wave = heard.indices.map { sin(2 * .pi * frequency * Double($0) / 48000 + shift) }
            let amount = zip(heard, wave).reduce(0) { $0 + $1.0 * $1.1 } * 2 / Double(heard.count)
            for i in rest.indices { rest[i] -= amount * wave[i] }
        }
    }
    return (rest.reduce(0) { $0 + $1 * $1 } / heard.reduce(0) { $0 + $1 * $1 }).squareRoot()
}
for (name, share) in [("flat", distortion(.flat)), ("more bass", distortion(Equalizer.presets[1].equalizer)), ("150%", distortion(.flat, gain: 2.25))] {
    print("      \(name): \(String(format: "%.2f%%", share * 100)) distortion")
    expect(share < 0.03, "loud music stays clean with \(name)")
}

let filtered = fr_create(48000, 1, 0, 1)!
func pass(_ make: (Int) -> Float) -> [Float] {
    var source = (0..<1024).map(make), target = [Float](repeating: 0, count: 1024)
    source.withUnsafeMutableBytes { s in
        target.withUnsafeMutableBytes { t in
            var input = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 4096, mData: s.baseAddress))
            var output = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 4096, mData: t.baseAddress))
            fr_render(filtered, &input, &output)
        }
    }
    return target
}
var steady = true
for step in 0..<2000 { // faders thrown about while loud sound plays
    fr_set_band(filtered, UInt32(step % 5), Float.random(in: -12...12))
    steady = steady && pass { _ in Float.random(in: -1...1) }.allSatisfy { $0.isFinite && abs($0) <= 1 }
}
expect(steady, "stays stable while every band moves")
_ = pass { _ in .nan }
_ = pass { _ in 0.1 }
expect(pass { _ in 0.1 }.allSatisfy(\.isFinite), "recovers after a broken sample")
fr_set_band(filtered, 0, .nan)
fr_destroy(filtered)

let old = try? JSONDecoder().decode(LevelStore.self, from: Data(#"{"entries":{"Music":{"byDevice":{"pods":{"volume":0.3,"muted":false}},"last":{"volume":0.3,"muted":false}}}}"#.utf8))
expect(old?.setting(for: "Music", on: on("pods")) == AppSetting(volume: 0.3, muted: false), "levels saved before the equalizer still load")
var tuned = LevelStore()
tuned.setEqualizer(Equalizer([6, 0, 0, 0, 0]), for: "Music", on: on("pods"))
tuned.setLevel(volume: 0.5, muted: false, for: "Music", on: on("pods"))
expect(tuned.setting(for: "Music", on: on("pods")).equalizer.gains.first == 6, "changing the volume keeps the equalizer")
let reloaded = try? JSONDecoder().decode(LevelStore.self, from: JSONEncoder().encode(tuned))
expect(reloaded == tuned, "the equalizer survives saving")
expect(!AppSetting(volume: 1, muted: false, equalizer: Equalizer([0, 0, 1, 0, 0])).isNeutral, "an app with an equalizer is not left alone")
tuned.reset("Music", on: on("pods"))
expect(tuned.setting(for: "Music", on: on("pods")).isNeutral, "reset also flattens the equalizer")

let analyzer = SpectrumAnalyzer()
func tone(_ frequency: Double, _ level: Double, rate: Double = 48000) -> [Float] {
    (0..<SpectrumAnalyzer.size).map { Float(level * sin(2 * .pi * frequency * Double($0) / rate)) }
}
for (frequency, rate) in [(100.0, 48000.0), (440, 48000), (5000, 48000), (440, 44100), (440, 96000), (1000, 16000)] {
    let bands = analyzer.bands(of: tone(frequency, 0.1, rate: rate), rate: rate)
    let found = SpectrumAnalyzer.frequency(ofBand: Double(bands.indices.max { bands[$0] < bands[$1] }!))
    expect(abs(log2(found / frequency)) < 0.25, "\(Int(frequency)) Hz at \(Int(rate)) lands on its own bar (\(Int(found)) Hz)")
}
for rate in [96000.0, 192000, 384000] {
    let step = SpectrumAnalyzer.reduction(for: rate)
    let bass = (0..<SpectrumAnalyzer.size * step).map { Float(0.1 * sin(2 * .pi * 100 * Double($0) / rate)) }
    let bands = analyzer.bands(ofFull: bass, rate: rate)
    let found = SpectrumAnalyzer.frequency(ofBand: Double(bands.indices.max { bands[$0] < bands[$1] }!))
    expect(abs(log2(found / 100)) < 0.25, "bass is still sharp at \(Int(rate)) Hz (\(Int(found)) Hz)")
}
expect(analyzer.bands(of: tone(440, 0), rate: 48000).allSatisfy { $0 == 0 }, "silence shows no bars")
expect(analyzer.bands(of: tone(440, 1), rate: 48000).allSatisfy { (0...1).contains($0) }, "bars stay in range at full volume")

let ring = fr_create(48000, 0, 0, 1)!
var sent: Float = 0
for _ in 0..<40 { // 40 × 512 frames, so the history wraps around
    var frames = [Float]()
    for _ in 0..<512 { sent += 1; frames += [sent, sent] }
    var silent = [Float](repeating: 0, count: 1024)
    frames.withUnsafeMutableBytes { source in
        silent.withUnsafeMutableBytes { target in
            var input = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 4096, mData: source.baseAddress))
            var output = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 4096, mData: target.baseAddress))
            fr_render(ring, &input, &output)
        }
    }
}
var latest = [Float](repeating: 0, count: 2048)
expect(fr_copy_recent(ring, &latest, 2048) == 20480 && latest.first == 18433 && latest.last == 20480, "the latest sound is read back in order")
fr_destroy(ring)

var silence = SilenceTracker()
_ = silence.hear(["Radio": 0, "Music": 0.3], now: 0)
silence.finish(now: 1)
expect(silence.silent.isEmpty, "a short listen proves nothing")
_ = silence.hear(["Radio": 0, "Music": 0.3], now: 10)
_ = silence.hear(["Radio": 0, "Music": 0], now: 13.5)
silence.finish(now: 13.6)
expect(silence.silent == ["Radio"], "an app with an open but silent connection is noticed")
expect(silence.hear(["Radio": 0.2], now: 20) && silence.silent.isEmpty, "it comes back as soon as it is heard")

func row(_ id: String, _ playing: Bool) -> MixerApp { MixerApp(identity: AppIdentity(id: id, name: id, bundlePath: nil), isPlaying: playing, error: nil) }
var roster = Roster()
func listed(_ apps: [MixerApp], at now: Double, adjusted: Set<String> = []) -> [String] {
    roster.rows(for: apps, isAdjusted: adjusted.contains, now: now).map(\.identity.name)
}
expect(listed([row("Quiet", false)], at: 0) == ["System Sounds"], "silent apps are not listed, system sounds always are")
expect(listed([row("Zoom", true), row("Music", true)], at: 10) == ["Music", "Zoom", "System Sounds"], "playing apps are listed by name")
expect(listed([row("Zoom", true), row("Music", false)], at: 40) == ["Music", "Zoom", "System Sounds"], "an app stays for a moment after its sound")
expect(listed([row("Zoom", true), row("Music", false)], at: 75) == ["Zoom", "System Sounds"], "then it leaves the list")
expect(listed([row("Zoom", false)], at: 500, adjusted: ["Zoom"]) == ["Zoom", "System Sounds"], "an adjusted app stays listed")

expect(listed([row("Zoom", false)], at: 510) == ["Zoom", "System Sounds"], "and for a moment after it is put back")
var radio = row("Radio", false)
radio.isHidden = true
let quiet = roster.rows(for: [radio], isAdjusted: { _ in false }, now: 900)
expect(quiet.first?.id == "Radio" && quiet.first?.isHidden == true, "an app with a silent connection is hidden but still within reach")
expect(roster.rows(for: [radio], isAdjusted: { _ in true }, now: 900).first?.isHidden == false, "unless the user has adjusted it")

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
