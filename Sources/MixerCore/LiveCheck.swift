import AudioToolbox
import CoreAudio
import Foundation

/// End-to-end check of the real engine. A child process plays a steady tone to the given device, the engine changes
/// its volume, and a second tap on this process measures what we actually send to Core Audio.
///
/// It has to run inside the signed app bundle, since that is what holds the audio permission. Use a virtual device
/// such as Background Music's to keep it silent, or
/// add `quiet` for a real one, which plays the tone at -66 dB.
public enum LiveCheck {
    static let toneLevel: Float = CommandLine.arguments.contains("quiet") ? 0.0005 : 0.25
    private static let tolerance = toneLevel * 0.04

    public static func playTone(deviceUID: String) -> Never {
        guard let device = AudioDevice.all().first(where: { $0.uid == deviceUID }) else { fail("no device \(deviceUID)") }
        let rate = device.id.get(kAudioDevicePropertyNominalSampleRate, default: Float64(0)) ?? 48000
        var phase = 0.0
        var proc: AudioDeviceIOProcID?
        AudioDeviceCreateIOProcIDWithBlock(&proc, device.id, nil) { _, _, _, output, _ in
            let list = UnsafeMutableAudioBufferListPointer(output)
            let start = phase
            for buffer in list {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let channels = Int(buffer.mNumberChannels), frames = Int(buffer.mDataByteSize) / 4 / channels
                phase = start
                for f in 0..<frames {
                    let v = toneLevel * Float(sin(phase))
                    phase += 2 * .pi * 440 / rate
                    for c in 0..<channels { data[f * channels + c] = v }
                }
            }
        }
        AudioDeviceStart(device.id, proc)
        let parent = getppid()
        while getppid() == parent { sleep(1) } // never outlive the check
        exit(0)
    }

    public static func run(deviceUID: String) -> Never {
        setbuf(stdout, nil)
        guard let device = AudioDevice.all().first(where: { $0.uid == deviceUID }) else { fail("no device \(deviceUID)") }
        print("device: \(device.name), permission: \(CapturePermission.current)")
        if CapturePermission.current == .notDetermined {
            let answered = DispatchSemaphore(value: 0)
            CapturePermission.request { _ in answered.signal() }
            _ = answered.wait(timeout: .now() + 60)
        }
        guard [.granted, .unknown].contains(CapturePermission.current) else { fail("permission \(CapturePermission.current)") }

        let startRate = device.id.get(kAudioDevicePropertyNominalSampleRate, default: Float64(0)) ?? 0
        let tone = Process()
        tone.executableURL = Bundle.main.executableURL
        tone.arguments = ["--tone", deviceUID] + CommandLine.arguments.filter { $0 == "quiet" }
        do { try tone.run() } catch { fail("\(error)") }
        defer { tone.terminate() }

        let lock = NSLock()
        nonisolated(unsafe) var apps: [MixerApp] = []
        nonisolated(unsafe) var levels: [[String: AppLevel]] = []
        let engine = MixerEngine(settings: [:]) { new in lock.withLock { apps = new } } onLevels: { new in lock.withLock { levels.append(new) } }
        engine.onlyPID = tone.processIdentifier
        engine.start()
        Thread.sleep(forTimeInterval: 1.5)
        guard let app = lock.withLock({ apps.first { $0.identity.id == Bundle.main.bundleIdentifier } }) else {
            tone.terminate()
            fail("the engine did not see the tone; it saw \(apps.map(\.identity.name))")
        }

        var failures = 0
        func expect(_ name: String, _ ok: Bool, _ detail: String) {
            print("\(ok ? "PASS" : "FAIL")  \(name): \(detail)")
            if !ok { failures += 1 }
        }
        func sessionPeaks(after wait: Double = 0.6) -> (input: Float, output: Float)? {
            Thread.sleep(forTimeInterval: wait)
            _ = engine.takePeaks()
            Thread.sleep(forTimeInterval: 0.4)
            return engine.takePeaks()[app.id]
        }

        expect("100% leaves the app untouched", sessionPeaks() == nil, "no tap")

        engine.setMetering(true)
        Thread.sleep(forTimeInterval: 2)
        let metered = lock.withLock { levels.compactMap { $0[app.id] } }
        expect("the meter hears an untouched app", abs((metered.last?.peak ?? -1) - toneLevel) < tolerance && sessionPeaks() == nil,
               "\(metered.count) readings, last \(metered.last?.peak ?? -1), app still untouched")
        // The quiet tone is below what the bars show.
        if toneLevel > 0.01, let bands = metered.last?.bands, let highest = bands.indices.max(by: { bands[$0] < bands[$1] }) {
            let frequency = SpectrumAnalyzer.frequency(ofBand: Double(highest))
            expect("the tone shows up at its own pitch", abs(frequency - 440) < 45, "highest bar at \(Int(frequency)) Hz, tone is 440")
        }
        engine.setMetering(false)
        Thread.sleep(forTimeInterval: 0.3)
        let before = lock.withLock { levels.count }
        Thread.sleep(forTimeInterval: 0.3)
        expect("the meter stops with the menu", lock.withLock { levels.count } == before, "no more readings")

        // Watches our own output without muting or adding to it.
        var probe: TapSession?
        let ownObject = { AudioObjectID.system.getIDs(kAudioHardwarePropertyProcessObjectList)
            .first { $0.get(kAudioProcessPropertyPID, default: pid_t(0)) == getpid() } }

        for (volume, muted) in [(0.5, false), (1.5, false), (0.5, true), (0.2, false)] {
            let setting = AppSetting(volume: volume, muted: muted)
            engine.set(setting, for: app.id)
            let peaks = sessionPeaks(after: 1)
            if probe == nil, let own = ownObject() {
                probe = try? TapSession(processes: [own], device: device, gain: 0, mute: .unmuted)
                try? probe?.start()
                Thread.sleep(forTimeInterval: 0.5)
            }
            _ = probe?.takePeaks()
            Thread.sleep(forTimeInterval: 0.4)
            let sent = probe?.takePeaks().input ?? -1
            let wanted = toneLevel * setting.gain
            let label = muted ? "mute" : "\(Int(volume * 100))%"
            expect("\(label) captures the tone", abs((peaks?.input ?? -1) - toneLevel) < tolerance, "peak \(peaks?.input ?? -1), want \(toneLevel)")
            expect("\(label) sends the right level", abs(sent - wanted) < tolerance, "peak \(sent), want \(wanted)")
        }

        engine.rebuildForCheck()
        let rebuilt = sessionPeaks(after: 1.5)
        expect("survives a device rebuild", abs((rebuilt?.output ?? -1) - toneLevel * 0.04) < tolerance, "peak \(rebuilt?.output ?? -1), want \(toneLevel * 0.04)")
        let rate = device.id.get(kAudioDevicePropertyNominalSampleRate, default: Float64(0)) ?? 0
        expect("output keeps its sample rate", rate == startRate, "\(startRate) then \(rate)")

        // What a change of the main output does with the levels.
        engine.replace(settings: [app.id: AppSetting(volume: 0.5, muted: false)])
        Thread.sleep(forTimeInterval: 0.1)
        _ = engine.takePeaks()
        Thread.sleep(forTimeInterval: 0.08)
        let held = engine.takePeaks()[app.id]?.output ?? -1
        expect("the old device keeps its level until the switch", abs(held - toneLevel * 0.04) < tolerance, "peak \(held), want \(toneLevel * 0.04)")
        if AudioDevice.current() != device {
            // The tone never follows the main output, like an app that is slow to.
            let waiting = sessionPeaks(after: 0.4)?.output ?? -1
            expect("an app slow to move keeps its level", abs(waiting - toneLevel * 0.04) < tolerance, "peak \(waiting), want \(toneLevel * 0.04)")
        }
        let switched = sessionPeaks(after: 2)
        expect("then the new level applies", abs((switched?.output ?? -1) - toneLevel * 0.25) < tolerance, "peak \(switched?.output ?? -1), want \(toneLevel * 0.25)")
        engine.replace(settings: [:])
        expect("an app without a level there is let go", sessionPeaks(after: 2.5) == nil, "no tap")
        engine.replace(settings: [app.id: AppSetting(volume: 0.2, muted: false)])
        let asked = Date()
        while engine.outputForCheck(app.id) == nil, Date().timeIntervalSince(asked) < 2 { Thread.sleep(forTimeInterval: 0.01) }
        let took = Date().timeIntervalSince(asked)
        expect("an untouched app is turned down without waiting", took < 1, String(format: "%.2fs", took))
        _ = sessionPeaks()

        // The tone is at 440 Hz, between the 250 Hz and 1 kHz bands.
        engine.set(AppSetting(volume: 1, muted: false, equalizer: Equalizer([0, -10, -10, 0, 0])), for: app.id)
        let cut = sessionPeaks(after: 1)
        expect("the equalizer works at 100%", (cut?.output ?? 1) < toneLevel * 0.5 && (cut?.output ?? 0) > toneLevel * 0.1, "peak \(cut?.output ?? -1) from \(toneLevel)")

        // `--route-to <uid>` moves the tone to a second device and listens for dropouts there.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--route-to"), args.count > i + 1 {
            guard let other = AudioDevice.all().first(where: { $0.uid == args[i + 1] }) else { tone.terminate(); fail("no device \(args[i + 1])") }
            func isRunning() -> Bool { (other.id.get(kAudioDevicePropertyDeviceIsRunningSomewhere, default: UInt32(0)) ?? 0) != 0 }
            print("      \(other.name) in use before: \(isRunning())")
            engine.set(AppSetting(volume: 1, muted: false, output: other.uid), for: app.id)
            let routed = sessionPeaks(after: 1.5)
            expect("moves to \(other.name)", engine.outputForCheck(app.id) == other.uid && isRunning(), "session there, device running")
            expect("keeps its level there", abs((routed?.output ?? -1) - toneLevel) < tolerance, "peak \(routed?.output ?? -1), want \(toneLevel)")
            var lowest = Float.infinity
            for _ in 0..<100 {
                Thread.sleep(forTimeInterval: 0.1)
                lowest = min(lowest, engine.takePeaks()[app.id]?.output ?? 0)
            }
            expect("plays there for 10 s without dropouts", lowest > toneLevel * 0.9, "lowest peak \(lowest)")
            engine.set(AppSetting(volume: 0.5, muted: false, output: "gone"), for: app.id)
            _ = sessionPeaks(after: 1)
            expect("a missing device falls back", engine.outputForCheck(app.id) == device.uid, engine.outputForCheck(app.id) ?? "none")
        }

        engine.set(.neutral, for: app.id)
        expect("back to 100% removes the tap", sessionPeaks(after: 2.5) == nil, "no tap")
        let began = Date()
        engine.stop()
        expect("stops promptly", Date().timeIntervalSince(began) < 1, String(format: "%.2fs", Date().timeIntervalSince(began)))
        probe = nil
        tone.terminate()
        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }

    private static func fail(_ message: String) -> Never {
        print("FAIL  \(message)")
        exit(1)
    }
}
