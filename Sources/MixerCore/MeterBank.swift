import CoreAudio
import Foundation

/// Listen-only taps that measure apps Faders is not controlling.
///
/// Starting one can take a good part of a second, so they are built on a queue of their own and never hold up the
/// engine.
final class MeterBank {
    /// `generation` goes up when the devices change, which makes every earlier tap out of date.
    struct Target: Equatable { let processes: [AudioObjectID]; let device: AudioDevice; let generation: Int }

    private struct Meter { let target: Target; let session: TapSession; var cycles: UInt64 = 0; var advancedAt = DispatchTime.now() }

    private let queue = DispatchQueue(label: "local.faders.meters", qos: .utility)
    private let lock = NSLock()
    private var wanted: [String: Target] = [:] // guarded by `lock`
    private var live: [String: Meter] = [:] // guarded by `lock`, changed only on `queue`

    /// Builds and drops taps until they match `targets`.
    func update(_ targets: [String: Target]) {
        let changed = lock.withLock {
            defer { wanted = targets }
            return wanted != targets
        }
        if changed { queue.async { [self] in settle() } }
    }

    /// Devices being listened to, or about to be.
    var devices: Set<AudioObjectID> { lock.withLock { Set(wanted.values.map(\.device.id)) } }

    /// Waits until every tap is gone.
    func stop() {
        update([:])
        queue.sync {}
    }

    /// Sound since the last call for each app being measured. Leaves out a tap that has stalled, since its zero says
    /// nothing about the app.
    func takeLevels(with analyzer: SpectrumAnalyzer) -> [String: AppLevel] {
        lock.withLock {
            let now = DispatchTime.now()
            var levels: [String: AppLevel] = [:]
            for (id, meter) in live {
                let cycles = meter.session.cycles
                if cycles != meter.cycles {
                    live[id]?.cycles = cycles
                    live[id]?.advancedAt = now
                } else if now.uptimeNanoseconds - meter.advancedAt.uptimeNanoseconds > 500_000_000 {
                    continue
                }
                levels[id] = meter.session.takeLevel(with: analyzer)
            }
            return levels
        }
    }

    private func settle() {
        for id in lock.withLock({ Array(live.keys) }) where lock.withLock({ wanted[id] != live[id]?.target }) {
            let old = lock.withLock { live.removeValue(forKey: id) } // let go outside the lock, as that is slow
            old?.session.stop()
        }
        for id in lock.withLock({ wanted.keys.filter { live[$0] == nil } }) {
            // The menu may have closed since, so look again before each one.
            guard let target = lock.withLock({ wanted[id] }) else { continue }
            // Failing only costs that app its meter.
            guard let session = try? TapSession(processes: target.processes, device: target.device, gain: 0, mute: .unmuted),
                  (try? session.start()) != nil else { continue }
            lock.withLock { live[id] = Meter(target: target, session: session) }
        }
    }
}
