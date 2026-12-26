import CoreAudio
import Foundation
import RenderCore

/// Takes over the sound of a set of processes and plays it back at another gain.
///
/// The tap silences the processes at the source. A private aggregate device pairs that tap with the real output, so
/// one IOProc can read the captured audio and write it out on the same clock. Everything here is private to this
/// process, so if the app dies macOS removes it all and the tapped apps play normally again.
///
/// Not thread safe: use from one queue. Only `setGain`, `setEqualizer`, `cycles` and `takePeaks` may be used from elsewhere.
final class TapSession {
    static let uidPrefix = "local.faders.aggregate."

    let device: AudioDevice
    private(set) var processes: [AudioObjectID]
    private(set) var isRunning = false
    private var renderer: OpaquePointer?
    private let description: CATapDescription
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var rate = 48000.0
    private lazy var recent = [Float](repeating: 0, count: SpectrumAnalyzer.size * SpectrumAnalyzer.reduction(for: rate))
    private var heard = (captured: UInt64(0), at: DispatchTime.now())

    init(processes: [AudioObjectID], device: AudioDevice, gain: Float, equalizer: Equalizer = .flat, crossDevice: Bool = false, mute: CATapMuteBehavior = .muted) throws {
        self.processes = processes
        self.device = device
        description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.name = "Faders"
        description.isPrivate = true
        description.muteBehavior = mute

        do {
            try check(AudioHardwareCreateProcessTap(description, &tapID), "Creating the audio tap")
            let config = Self.composition(device: device, tapUID: description.uuid.uuidString, crossDevice: crossDevice)
            try check(AudioHardwareCreateAggregateDevice(config as CFDictionary, &aggregateID), "Creating the mix device")
            rate = aggregateID.get(kAudioDevicePropertyNominalSampleRate, default: Float64(0)) ?? 48000
            let (left, right) = Self.stereoPair(of: device)
            guard let renderer = fr_create(rate, gain, left, right) else {
                throw AudioError(operation: "Allocating the renderer", status: kAudio_MemFullError)
            }
            self.renderer = renderer
            setEqualizer(equalizer)
            try check(AudioDeviceCreateIOProcID(aggregateID, fr_ioproc, UnsafeMutableRawPointer(renderer), &procID), "Creating the audio callback")
            try listenToTapOnly()
        } catch {
            // Every stored property is set by now, so deinit runs and cleans up whatever was made.
            throw error
        }
    }

    deinit {
        // This order matters: the callback must be gone before the state it uses.
        if let procID {
            if isRunning { AudioDeviceStop(aggregateID, procID) }
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        fr_destroy(renderer)
    }

    func start() throws {
        guard !isRunning else { return }
        if let renderer { fr_reset_fade(renderer) }
        try check(AudioDeviceStart(aggregateID, procID), "Starting playback")
        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
        AudioDeviceStop(aggregateID, procID)
        isRunning = false
    }

    func setGain(_ gain: Float) { if let renderer { fr_set_gain(renderer, gain) } }

    func setEqualizer(_ equalizer: Equalizer) {
        guard let renderer else { return }
        for (band, gain) in equalizer.gains.enumerated() { fr_set_band(renderer, UInt32(band), Float(gain)) }
    }

    /// Swaps the tapped processes in place, without a gap in the audio.
    func update(processes new: [AudioObjectID]) throws {
        guard new != processes else { return }
        description.processes = new
        try tapID.set(kAudioTapPropertyDescription, to: Unmanaged.passUnretained(description))
        processes = new
    }

    /// Goes up with every audio callback, so a stuck device can be noticed.
    var cycles: UInt64 { renderer.map { fr_cycle_count($0) } ?? 0 }

    func takePeaks() -> (input: Float, output: Float) {
        guard let renderer else { return (0, 0) }
        return (fr_take_input_peak(renderer), fr_take_output_peak(renderer))
    }

    /// Peak since the last call and the frequencies of the last moment, both before the gain.
    func takeLevel(with analyzer: SpectrumAnalyzer) -> AppLevel {
        guard let renderer else { return AppLevel(peak: 0, bands: []) }
        let peak = fr_take_input_peak(renderer)
        let captured = fr_copy_recent(renderer, &recent, UInt32(recent.count)), now = DispatchTime.now()
        if captured != heard.captured { heard = (captured, now) }
        // Nothing new for a while means the samples are old, not that the note is held.
        let isFresh = captured > 0 && now.uptimeNanoseconds - heard.at.uptimeNanoseconds < 200_000_000
        return AppLevel(peak: peak, bands: isFresh ? analyzer.bands(ofFull: recent, rate: rate) : [])
    }

    // MARK: Private

    private static func stereoPair(of device: AudioDevice) -> (UInt32, UInt32) {
        let pair = device.id.get(kAudioDevicePropertyPreferredChannelsForStereo, kAudioObjectPropertyScopeOutput,
                                 default: (UInt32(1), UInt32(2))) ?? (1, 2)
        return pair.0 > 0 && pair.1 > 0 ? (pair.0 - 1, pair.1 - 1) : (0, 1)
    }

    private static func composition(device: AudioDevice, tapUID: String, crossDevice: Bool) -> [String: Any] {
        // Aggregates cannot be nested, so a Multi-Output Device is rebuilt from its members.
        var members = [device.uid], main = device.uid, stacked = false
        if let own = device.id.getObject(kAudioAggregateDevicePropertyComposition, as: NSDictionary.self) as? [String: Any],
           let subs = own[kAudioAggregateDeviceSubDeviceListKey] as? [[String: Any]] {
            let uids = subs.compactMap { $0[kAudioSubDeviceUIDKey] as? String }
            if let first = uids.first {
                members = uids
                main = (own[kAudioAggregateDeviceMainSubDeviceKey] as? String).flatMap { uids.contains($0) ? $0 : nil } ?? first
                stacked = (own[kAudioAggregateDeviceIsStackedKey] as? NSNumber)?.boolValue ?? false
            }
        }
        // Two devices have two clocks, so sound moved between them needs correcting. Otherwise it is left off for
        // Bluetooth and virtual devices, where it is reported to add regular clicks.
        let driftCompensation = crossDevice || ![kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE,
                                  kAudioDeviceTransportTypeVirtual].contains(device.transport)
        return [
            kAudioAggregateDeviceNameKey: "Faders",
            kAudioAggregateDeviceUIDKey: uidPrefix + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: stacked,
            kAudioAggregateDeviceMainSubDeviceKey: main,
            kAudioAggregateDeviceSubDeviceListKey: members.map {
                [kAudioSubDeviceUIDKey: $0, kAudioSubDeviceDriftCompensationKey: $0 != main] as [String: Any]
            },
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: driftCompensation] as [String: Any]],
        ]
    }

    /// Headsets have a microphone on the same device. Leaving it off avoids the orange dot and call-quality Bluetooth.
    private func listenToTapOnly() throws {
        guard let procID else { return }
        let count = aggregateID.getIDs(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).count
        let hardware = aggregateID.getIDs(kAudioAggregateDevicePropertyActiveSubDeviceList)
            .map { $0.getIDs(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).count }.reduce(0, +)
        // If the tap did not join, the last stream would be a microphone, and we would play it out loud.
        guard count == hardware + 1 else {
            throw AudioError(operation: "Connecting the tap (\(count) inputs, \(hardware) from hardware)", status: kAudioHardwareIllegalOperationError)
        }
        guard hardware > 0 else { return }
        let offset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!
        let size = offset + count * MemoryLayout<UInt32>.size
        let raw = UnsafeMutableRawPointer.allocate(byteCount: max(size, MemoryLayout<AudioHardwareIOProcStreamUsage>.size), alignment: 8)
        defer { raw.deallocate() }
        let usage = raw.bindMemory(to: AudioHardwareIOProcStreamUsage.self, capacity: 1)
        usage.pointee.mIOProc = unsafeBitCast(procID, to: UnsafeMutableRawPointer.self)
        usage.pointee.mNumberStreams = UInt32(count)
        let flags = raw.advanced(by: offset).assumingMemoryBound(to: UInt32.self)
        for i in 0..<count { flags[i] = i == count - 1 ? 1 : 0 } // the tap comes last
        var address = AudioObjectID.address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        try check(AudioObjectSetPropertyData(aggregateID, &address, 0, nil, UInt32(size), raw), "Turning off microphone input")
    }
}
