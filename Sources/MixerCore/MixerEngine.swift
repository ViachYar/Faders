import AppKit
import CoreAudio
import Foundation

public struct MixerApp: Identifiable, Equatable, Sendable {
    public let identity: AppIdentity
    public let isPlaying: Bool
    public let error: String?
    /// Holds a connection open without a sound: not worth a row, but it can still be controlled.
    public var isHidden = false
    public var id: String { identity.id }
}

/// Decides which apps need a tap and keeps those taps matched to reality.
///
/// Every event (process list, playback, device, sleep, settings) ends in `reconcile()`, which compares what should
/// exist with what does. An app at 100% has no tap at all, so its audio is never touched.
///
/// An app's tap exists for as long as the app does, so a quiet app cannot blurt out sound at full volume before we
/// react. Its IO only runs while the app plays, so an idle app does not keep the output device awake.
public final class MixerEngine {
    private struct ProcessInfo { let pid: pid_t; let identity: AppIdentity; let listeners: [PropertyListener] }
    private struct Failure { let text: String; let device: AudioDevice; let attempts: Int; let retryAt: DispatchTime }
    private struct AppState { let identity: AppIdentity; var processes: [AudioObjectID] = []; var playing: [AudioObjectID] = [] }

    /// Set by the live check, to leave the user's own apps alone.
    var onlyPID: pid_t?

    private let queue = DispatchQueue(label: "local.faders.engine", qos: .userInitiated)
    private let onUpdate: @Sendable ([MixerApp]) -> Void
    private let onLevels: @Sendable ([String: AppLevel]) -> Void

    // Everything below is confined to `queue`.
    private var settings: [String: AppSetting]
    private var processes: [AudioObjectID: ProcessInfo] = [:]
    private var sessions: [String: TapSession] = [:]
    private var failures: [String: Failure] = [:]
    private var stale: Set<String> = []
    private var settleUntil: DispatchTime?
    /// How long apps get to follow a change of the main output.
    private var movingUntil: DispatchTime?
    private var progress: [String: (cycles: UInt64, at: DispatchTime)] = [:]
    private var roster = Roster()
    private var silence = SilenceTracker()
    /// Measures apps at 100%, only while the menu shows meters.
    private let meters = MeterBank()
    private var meterGeneration = 0
    private let analyzer = SpectrumAnalyzer()
    private var meterTimer: DispatchSourceTimer?
    private var idleSince: [String: DispatchTime] = [:]
    private var neutralSince: [String: DispatchTime] = [:]
    private var systemListeners: [PropertyListener] = []
    private var deviceListeners: [AudioObjectID: [PropertyListener]] = [:]
    private var pending: DispatchWorkItem?
    private var running = false
    private var asleep = false
    private var wakeObservers: [NSObjectProtocol] = []

    private static let safetyInterval = 10.0
    /// Long enough that notification sounds in normal use find the audio already running.
    private static let idleGrace = 30.0
    private static let neutralGrace = 1.5

    public init(settings: [String: AppSetting], onUpdate: @escaping @Sendable ([MixerApp]) -> Void,
                onLevels: @escaping @Sendable ([String: AppLevel]) -> Void = { _ in }) {
        self.settings = settings
        self.onUpdate = onUpdate
        self.onLevels = onLevels
    }

    // MARK: Control

    public func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            listen()
            reconcile()
        }
    }

    /// Returns once every tap is gone and apps are back to their own volume.
    public func stop() {
        queue.sync {
            running = false
            pending?.cancel()
            systemListeners = []
            deviceListeners = [:]
            processes = [:]
            sessions = [:]
            meterTimer?.cancel()
            meterTimer = nil
        }
        meters.stop()
        wakeObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        wakeObservers = []
    }

    public func set(_ setting: AppSetting, for id: String) {
        queue.async { [self] in
            let old = settings[id] ?? .neutral
            settings[id] = setting.isNeutral ? nil : setting
            failures[id] = nil
            // A session that is about to move keeps its gain, since the new one may be too loud for the old device.
            if let session = sessions[id], old.output == setting.output {
                session.setGain(setting.gain)
                session.setEqualizer(setting.equalizer)
                if old.isNeutral == setting.isNeutral { return }
            }
            if running { reconcile() }
        }
    }

    /// Swaps in a whole new set, as when another output device brings its own levels. Apps not in it go to 100%.
    public func replace(settings new: [String: AppSetting]) {
        queue.async { [self] in
            guard new != settings else { return }
            // The new levels are for the new device. Sessions still playing on the old one keep theirs until replaced.
            stale.formUnion(sessions.keys.filter { new[$0] != settings[$0] })
            settings = new
            failures = [:]
            settleUntil = .now() + 0.25
            movingUntil = .now() + 1.5
            if running { reconcile() }
        }
    }

    /// Reports the sound of every playing app about 30 times a second while on.
    public func setMetering(_ on: Bool) {
        queue.async { [self] in
            guard running, on != (meterTimer != nil) else { return }
            if on {
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + 0.033, repeating: 0.033, leeway: .milliseconds(4))
                timer.setEventHandler { [weak self] in self?.readMeters() }
                timer.resume()
                meterTimer = timer
            } else {
                meterTimer?.cancel()
                meterTimer = nil
                silence.finish(now: Self.uptime)
            }
            reconcile()
        }
    }

    /// Call after the user has answered the permission prompt.
    public func permissionChanged() {
        queue.async { [self] in if running { failures = [:]; reconcile() } }
    }

    /// Peak levels since the last call, for apps being processed right now.
    public func takePeaks() -> [String: (input: Float, output: Float)] {
        queue.sync { sessions.filter(\.value.isRunning).mapValues { $0.takePeaks() } }
    }

    /// UID of the device an app is being played on right now.
    func outputForCheck(_ id: String) -> String? { queue.sync { sessions[id]?.device.uid } }

    /// Goes through the same steps as a real device change.
    func rebuildForCheck() { queue.async { [self] in devicesChanged(rebuild: true) } }

    // MARK: Events

    private func listen() {
        listenToSystem()
        let center = NSWorkspace.shared.notificationCenter
        wakeObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
                self?.queue.async { self?.asleep = true }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
                self?.queue.async { self?.asleep = false; self?.devicesChanged(rebuild: true) }
            },
        ]
    }

    private func listenToSystem() {
        systemListeners = [
            PropertyListener(.system, kAudioHardwarePropertyProcessObjectList, queue: queue) { [weak self] in self?.schedule(after: 0) },
            PropertyListener(.system, kAudioHardwarePropertyDefaultOutputDevice, queue: queue) { [weak self] in self?.devicesChanged(rebuild: true) },
            // A device chosen for one app may have come or gone.
            PropertyListener(.system, kAudioHardwarePropertyDevices, queue: queue) { [weak self] in self?.schedule(after: 0.25) },
            PropertyListener(.system, kAudioHardwarePropertyServiceRestarted, queue: queue) { [weak self] in
                guard let self, running else { return }
                // Core Audio forgot everything: objects, taps and listeners.
                processes = [:]
                deviceListeners = [:]
                sessions = [:]
                meters.update([:])
                listenToSystem()
                devicesChanged(rebuild: false)
            },
        ]
    }

    /// Device changes arrive in bursts, so nothing is built until they have settled.
    private func devicesChanged(rebuild: Bool) {
        guard running else { return }
        if rebuild { stale.formUnion(sessions.keys) }
        failures = [:]
        meters.update([:])
        meterGeneration += 1
        settleUntil = .now() + 0.25
        schedule(after: 0.25)
    }

    private func schedule(after delay: Double) {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.reconcile() }
        pending = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    // MARK: Reconcile

    private func reconcile() {
        guard running else { return }
        pending?.cancel()
        pending = nil
        let now = DispatchTime.now()
        var settling = 0.0
        if let settleUntil, settleUntil > now { settling = Self.seconds(from: now, to: settleUntil) } else { settleUntil = nil }

        let apps = readApps()
        let defaultDevice = AudioDevice.current()
        let allowed = [.granted, .unknown].contains(CapturePermission.current)
        var nextCheck: Double?
        func checkAgain(in seconds: Double) { nextCheck = min(nextCheck ?? .infinity, seconds) }

        for id in Array(sessions.keys) where apps[id] == nil { sessions[id] = nil }
        failures = failures.filter { apps[$0.key] != nil }
        progress = progress.filter { sessions[$0.key] != nil }
        if settling > 0 { checkAgain(in: settling) }

        for (id, app) in apps {
            let setting = settings[id] ?? .neutral

            if setting.isNeutral || !allowed {
                // Leave the tap in place briefly, so dragging through 100% does not click.
                guard sessions[id] != nil, allowed, let wait = remaining(&neutralSince, id, Self.neutralGrace) else {
                    sessions[id] = nil
                    neutralSince[id] = nil
                    failures[id] = nil
                    continue
                }
                checkAgain(in: wait)
            } else {
                neutralSince[id] = nil
            }

            // Building waits for the devices to settle, except for an app that nothing is holding down yet.
            guard settling == 0 || (sessions[id] == nil && !setting.isNeutral), !asleep, let device = target(for: app, default: defaultDevice) else { continue }
            // Some apps are slow to follow the main output. Until they do, they keep the level they had.
            if let movingUntil, movingUntil > now, stale.contains(id), let old = sessions[id], old.device == device,
               let defaultDevice, device != defaultDevice, setting.output != device.uid {
                checkAgain(in: 0.1)
                continue
            }
            if let failure = failures[id], failure.device == device, failure.retryAt > now {
                checkAgain(in: Self.seconds(from: now, to: failure.retryAt))
                continue
            }
            if isStuck(id, app) { stale.insert(id) }
            do {
                try apply(app, setting: setting, device: device, default: defaultDevice)
                failures[id] = nil
                if let session = sessions[id], session.isRunning, app.playing.isEmpty {
                    if let wait = remaining(&idleSince, id, Self.idleGrace) { checkAgain(in: wait) } else { session.stop() }
                } else {
                    idleSince[id] = nil
                }
            } catch {
                sessions[id] = nil // drops the mute, so the app is audible again
                if settling > 0 { continue } // not a real failure yet, and the next pass is already due
                let attempts = (failures[id]?.attempts ?? 0) + 1
                let wait = min(0.5 * pow(2, Double(attempts - 1)), 30)
                failures[id] = Failure(text: String(describing: error), device: device, attempts: attempts, retryAt: .now() + wait)
                checkAgain(in: wait)
            }
        }

        updateMeters(apps, ready: allowed && settling == 0 && !asleep, defaultDevice: defaultDevice)
        watchDevices()
        publish(apps)
        // The slow check catches a missed notification, for example when an app quits and reopens quickly.
        if pending == nil { schedule(after: min(nextCheck.map { $0 + 0.05 } ?? .infinity, Self.safetyInterval)) }
    }

    private func apply(_ app: AppState, setting: AppSetting, device: AudioDevice, default defaultDevice: AudioDevice?) throws {
        let id = app.identity.id
        var replace = stale.remove(id) != nil
        if let old = sessions[id], !replace {
            replace = old.device != device
            if !replace, old.processes != app.processes {
                do { try old.update(processes: app.processes) } catch { replace = true }
            }
        }
        // The old session goes on muting the app until its replacement exists, so the switch is never loud.
        let old = replace ? sessions[id] : nil
        let session: TapSession
        if let current = sessions[id], !replace {
            session = current
        } else {
            let used = devicesUsed(by: app)
            let crossDevice = used.isEmpty ? defaultDevice != device : !used.contains(device.id)
            session = try TapSession(processes: app.processes, device: device, gain: setting.gain, equalizer: setting.equalizer, crossDevice: crossDevice)
        }
        old?.stop()
        sessions[id] = session
        session.setGain(setting.gain)
        session.setEqualizer(setting.equalizer)
        if !app.playing.isEmpty { try session.start() }
    }

    /// True when a session should be playing but its callback has not run for a while, as after a device drops out.
    private func isStuck(_ id: String, _ app: AppState) -> Bool {
        guard let session = sessions[id], session.isRunning, !app.playing.isEmpty else {
            progress[id] = nil
            return false
        }
        let now = DispatchTime.now(), cycles = session.cycles
        guard let last = progress[id], last.cycles == cycles else {
            progress[id] = (cycles, now)
            return false
        }
        guard Self.seconds(from: last.at, to: now) > 3 else { return false }
        progress[id] = nil
        return true
    }

    private static func seconds(from a: DispatchTime, to b: DispatchTime) -> Double {
        (Double(b.uptimeNanoseconds) - Double(a.uptimeNanoseconds)) / 1e9
    }

    /// Seconds left of a grace period that starts on the first call, or nil once it has run out.
    private func remaining(_ clock: inout [String: DispatchTime], _ id: String, _ grace: Double) -> Double? {
        let start = clock[id] ?? .now()
        clock[id] = start
        let left = grace - Self.seconds(from: start, to: .now())
        return left > 0 ? left : nil
    }

    private func readApps() -> [String: AppState] {
        let live = AudioObjectID.system.getIDs(kAudioHardwarePropertyProcessObjectList)
        let liveSet = Set(live)
        processes = processes.filter { liveSet.contains($0.key) }

        var apps: [String: AppState] = [:]
        for object in live.sorted() {
            guard let pid = object.get(kAudioProcessPropertyPID, default: pid_t(0)), pid != getpid(), onlyPID == nil || pid == onlyPID else { continue }
            if processes[object]?.pid != pid {
                guard let identity = AppResolver.resolve(pid: pid, bundleID: object.getString(kAudioProcessPropertyBundleID)) else { continue }
                let changed = { [weak self] in self?.schedule(after: 0) ?? () }
                processes[object] = ProcessInfo(pid: pid, identity: identity, listeners: [
                    // Some macOS versions are reported to only announce IsRunning, so watch both.
                    PropertyListener(object, kAudioProcessPropertyIsRunning, queue: queue, handler: changed),
                    PropertyListener(object, kAudioProcessPropertyIsRunningOutput, queue: queue, handler: changed),
                    PropertyListener(object, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput, queue: queue, handler: changed),
                ])
            }
            guard let identity = processes[object]?.identity else { continue }
            var app = apps[identity.id] ?? AppState(identity: identity)
            app.processes.append(object)
            if (object.get(kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) ?? 0) != 0 { app.playing.append(object) }
            apps[identity.id] = app
        }
        return apps
    }

    private func devicesUsed(by app: AppState) -> [AudioObjectID] {
        app.playing.flatMap { $0.getIDs(kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput) }
    }

    /// The device the user picked for the app if it is connected, else the default output, unless the app has chosen a device of its own, as call apps can.
    private func target(for app: AppState, default fallback: AudioDevice?) -> AudioDevice? {
        if let uid = settings[app.identity.id]?.output, let chosen = AudioDevice.all().first(where: { $0.uid == uid }) { return chosen }
        let used = devicesUsed(by: app)
        if used.isEmpty, !stale.contains(app.identity.id), let session = sessions[app.identity.id], AudioDevice(session.device.id) == session.device {
            return session.device // paused: stay put rather than rebuild
        }
        if let fallback, used.contains(fallback.id) { return fallback }
        return used.lazy.compactMap { AudioDevice($0) }.first ?? fallback
    }

    private static var uptime: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    private func updateMeters(_ apps: [String: AppState], ready: Bool, defaultDevice: AudioDevice?) {
        guard meterTimer != nil, ready else { return meters.update([:]) }
        meters.update(apps.reduce(into: [:]) { targets, app in
            guard sessions[app.key] == nil, !app.value.playing.isEmpty, let device = target(for: app.value, default: defaultDevice) else { return }
            targets[app.key] = .init(processes: app.value.playing, device: device, generation: meterGeneration)
        })
    }

    private func readMeters() {
        var levels = meters.takeLevels(with: analyzer)
        for (id, session) in sessions where session.isRunning { levels[id] = session.takeLevel(with: analyzer) }
        onLevels(levels)
        if silence.hear(levels.mapValues(\.peak), now: Self.uptime) { schedule(after: 0) }
    }

    private func watchDevices() {
        let inUse = Set(sessions.values.map(\.device.id)).union(meters.devices)
        deviceListeners = deviceListeners.filter { inUse.contains($0.key) }
        for device in inUse where deviceListeners[device] == nil {
            // The second one is for a Multi-Output Device whose members change.
            deviceListeners[device] = [kAudioDevicePropertyNominalSampleRate, kAudioAggregateDevicePropertyFullSubDeviceList]
                .filter { device.has($0) }
                .map { PropertyListener(device, $0, queue: queue) { [weak self] in self?.devicesChanged(rebuild: true) } }
        }
    }

    private func publish(_ apps: [String: AppState]) {
        silence.keep(playing: Set(apps.values.filter { !$0.playing.isEmpty }.map(\.identity.id)))
        let all = apps.values.map {
            let silent = silence.silent.contains($0.identity.id)
            return MixerApp(identity: $0.identity, isPlaying: !$0.playing.isEmpty && !silent, error: failures[$0.identity.id]?.text, isHidden: silent)
        }
        onUpdate(roster.rows(for: all, isAdjusted: { !(settings[$0] ?? .neutral).isNeutral },
                             now: Self.uptime))
    }
}
