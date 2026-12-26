import AppKit
import MixerCore
import Observation
import ServiceManagement

@MainActor
@Observable
final class MixerModel {
    private(set) var apps: [MixerApp] = []
    var visibleApps: [MixerApp] { apps.filter { !$0.isHidden } }
    private(set) var devices: [AudioDevice] = []
    private(set) var device: AudioDevice?
    /// Nil where the output has no software volume.
    private(set) var mainVolume: Double?
    private(set) var mainMuted = false
    private(set) var inputs: [AudioDevice] = []
    private(set) var input: AudioDevice?
    private(set) var inputVolume: Double?
    private(set) var inputMuted = false
    private(set) var shortcutsOn = false
    let meters = MeterLevels()
    let look: Look
    private(set) var headphones: [String: HeadphoneInfo] = [:]
    private(set) var permission = CapturePermission.current
    private(set) var launchesAtLogin = SMAppService.mainApp.status == .enabled
    var notice: String?

    private var levels: LevelStore
    @ObservationIgnored private var engine: MixerEngine!
    @ObservationIgnored private let savesSettings: Bool
    @ObservationIgnored private var monitors: [AudioDeviceMonitor] = []
    @ObservationIgnored private var shortcuts: Shortcuts!
    @ObservationIgnored private let overlay = LevelOverlay()
    @ObservationIgnored private var menuOpen = false
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var volumeSetAt = Date.distantPast
    @ObservationIgnored private var inputSetAt = Date.distantPast
    @ObservationIgnored private var icons: [String: NSImage] = [:]
    private static let levelsKey = "levels", oldSettingsKey = "appSettings", shortcutsKey = "shortcutsOff"

    /// `preview` settings are only shown: they reach neither the audio engine nor the saved settings.
    init(preview: [String: AppSetting]? = nil) {
        savesSettings = preview == nil
        look = Look(defaults: preview == nil ? .standard : nil)
        let current = AudioDevice.current(), all = AudioDevice.all()
        let outputs = Outputs(main: current?.uid, connected: Set(all.map(\.uid)))
        var levels = preview.map(LevelStore.init(migrating:)) ?? Self.savedLevels()
        levels.remember(on: outputs)
        device = current
        devices = all
        self.levels = levels
        engine = MixerEngine(settings: preview == nil ? levels.settings(on: outputs) : [:]) { [weak self] apps in
            Task { @MainActor in if self?.apps != apps { self?.apps = apps } }
        } onLevels: { [weak self] levels in
            Task { @MainActor in self?.meters.receive(levels) }
        }
        shortcuts = Shortcuts { [weak self] in self?.perform($0) }
    }

    private static func savedLevels() -> LevelStore {
        let defaults = UserDefaults.standard, decoder = JSONDecoder()
        if let data = defaults.data(forKey: levelsKey), let saved = try? decoder.decode(LevelStore.self, from: data) { return saved }
        let old = defaults.data(forKey: oldSettingsKey).flatMap { try? decoder.decode([String: AppSetting].self, from: $0) }
        return LevelStore(migrating: old ?? [:])
    }

    func start() {
        engine.start()
        monitors = [
            AudioDeviceMonitor(.output,
                onDevices: { [weak self] in MainActor.assumeIsolated { self?.refreshDevice() } },
                onVolume: { [weak self] in MainActor.assumeIsolated { self?.refreshVolume() } }),
            AudioDeviceMonitor(.input,
                onDevices: { [weak self] in MainActor.assumeIsolated { self?.refreshInput() } },
                onVolume: { [weak self] in MainActor.assumeIsolated { self?.refreshInputVolume() } }),
        ]
        refreshDevice()
        refreshInput()
        if savesSettings, !UserDefaults.standard.bool(forKey: Self.shortcutsKey) { shortcutsOn = shortcuts.enable() }
        if permission == .notDetermined { requestPermission() }
    }

    func stop() {
        saving?.cancel()
        save()
        shortcuts.disable()
        engine.stop()
    }

    func menuChanged(open: Bool) {
        guard open != menuOpen, savesSettings || open else { return } // a preview stays open
        menuOpen = open
        engine.setMetering(open)
        if open {
            notice = nil
            meters.start()
            refresh()
        } else {
            meters.stop()
        }
    }

    /// The menu was opened: catch up with things that send no notification.
    func refresh() {
        refreshPermission()
        launchesAtLogin = SMAppService.mainApp.status == .enabled
        refreshDevice()
        refreshInput()
        refreshHeadphones()
    }

    private func refreshPermission() {
        let latest = CapturePermission.current
        if latest != permission { permission = latest; engine.permissionChanged() }
    }

    private func refreshHeadphones() {
        Task {
            let latest = await Task.detached { HeadphoneInfo.read() }.value
            if headphones != latest { headphones = latest }
        }
    }

    // MARK: Apps

    private var outputs: Outputs { Outputs(main: device?.uid, connected: Set(devices.map(\.uid))) }

    func setting(for app: MixerApp) -> AppSetting { levels.setting(for: app.id, on: outputs) }

    func setVolume(_ volume: Double, for app: MixerApp) {
        // Snap to 100%, where the app is left untouched. Moving the slider also unmutes.
        change(app) { $0.setLevel(volume: abs(volume - 1) < 0.02 ? 1 : volume, muted: false, for: app.id, on: outputs) }
    }

    func toggleMute(_ app: MixerApp) {
        let now = setting(for: app)
        change(app) { $0.setLevel(volume: now.volume, muted: !now.muted, for: app.id, on: outputs) }
    }

    /// Nil follows the main output.
    func setOutput(_ uid: String?, for app: MixerApp) { change(app) { $0.setOutput(uid, for: app.id, on: outputs) } }

    func setEqualizer(_ equalizer: Equalizer, for app: MixerApp) { change(app) { $0.setEqualizer(equalizer, for: app.id, on: outputs) } }

    func reset(_ app: MixerApp) { change(app) { $0.reset(app.id, on: outputs) } }

    private func change(_ app: MixerApp, _ edit: (inout LevelStore) -> Void) {
        let before = setting(for: app)
        var edited = levels
        edit(&edited)
        levels = edited
        let after = setting(for: app)
        if after != before { engine.set(after, for: app.id) }
        saveSoon()
    }

    private func saveSoon() {
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { self?.save() }
        }
    }

    private func save() {
        guard savesSettings, let data = try? JSONEncoder().encode(levels) else { return }
        UserDefaults.standard.set(data, forKey: Self.levelsKey)
    }

    // MARK: Shortcuts

    func setShortcuts(on: Bool) {
        notice = nil
        if on { shortcutsOn = shortcuts.enable() } else { shortcuts.disable(); shortcutsOn = false }
        if on, !shortcutsOn { notice = "Could not turn on the shortcuts." }
        UserDefaults.standard.set(!on, forKey: Self.shortcutsKey)
    }

    private func perform(_ action: Shortcuts.Action) {
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        refreshPermission()
        guard permission == .granted || permission == .unknown else {
            return overlay.show(.init(icon: NSApp.applicationIconImage, title: "Faders needs system audio access", setting: nil))
        }
        let id = AppIdentity.id(of: front)
        guard let app = apps.first(where: { $0.id == id }) else {
            let name = front.localizedName ?? "This app"
            return overlay.show(.init(icon: front.icon, title: "\(name) is not playing sound", setting: nil))
        }
        let volume = setting(for: app).volume
        switch action {
        // Whole steps of 5%, so repeated presses land on 100% exactly.
        case .louder: setVolume(min(((volume * 20).rounded() + 1) / 20, AppSetting.maxVolume), for: app)
        case .quieter: setVolume(max(((volume * 20).rounded() - 1) / 20, 0), for: app)
        case .mute: toggleMute(app)
        }
        overlay.show(.init(icon: icon(for: app), title: app.identity.name, setting: setting(for: app), color: look.accent.color))
    }

    func icon(for app: MixerApp) -> NSImage? {
        guard let path = app.identity.bundlePath else { return nil }
        if let icon = icons[path] { return icon }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icons[path] = icon
        return icon
    }

    // MARK: Output

    private func refreshDevice() {
        device = AudioDevice.current()
        devices = AudioDevice.all()
        // Every output has its own levels. There may be no output for a moment while devices change.
        if savesSettings, device != nil {
            var remembered = levels
            remembered.remember(on: outputs)
            if remembered != levels { levels = remembered; saveSoon() }
            engine.replace(settings: levels.settings(on: outputs)) // does nothing if they are the same
        }
        volumeSetAt = .distantPast
        refreshVolume()
    }

    private func refreshVolume() {
        mainMuted = device?.isMuted ?? false
        // Some devices round the volume, which would tug at the slider during a drag.
        if Date.now.timeIntervalSince(volumeSetAt) > 0.3 { mainVolume = device?.volume }
    }

    func select(_ device: AudioDevice) {
        do { try device.makeDefault() } catch { notice = "Could not switch to \(device.name)." }
        refreshDevice()
    }

    func setMainVolume(_ value: Double) {
        mainVolume = value
        volumeSetAt = .now
        device?.setVolume(value)
        if mainMuted, value > 0 { device?.setMuted(false) }
    }

    func toggleMainMute() {
        device?.setMuted(!mainMuted)
        refreshDevice()
    }

    // MARK: Microphone

    private func refreshInput() {
        input = AudioDevice.current(.input)
        inputs = AudioDevice.all(.input)
        inputSetAt = .distantPast
        refreshInputVolume()
    }

    private func refreshInputVolume() {
        inputMuted = input?.isMuted ?? false
        if Date.now.timeIntervalSince(inputSetAt) > 0.3 { inputVolume = input?.volume }
    }

    func selectInput(_ device: AudioDevice) {
        do { try device.makeDefault() } catch { notice = "Could not switch to \(device.name)." }
        refreshInput()
    }

    func setInputVolume(_ value: Double) {
        inputVolume = value
        inputSetAt = .now
        input?.setVolume(value)
    }

    func toggleInputMute() {
        input?.setMuted(!inputMuted)
        refreshInputVolume()
    }

    // MARK: System

    func requestPermission() {
        CapturePermission.request { [weak self] _ in Task { @MainActor in self?.refresh() } }
    }

    enum SettingsPane: String {
        case sound = "com.apple.Sound-Settings.extension"
        case headphones = "com.apple.HeadphoneSettings"
        case audioCapture = "com.apple.preference.security?Privacy_ScreenCapture"
    }

    func open(_ pane: SettingsPane) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:" + pane.rawValue)!) }

    func setLaunchesAtLogin(_ on: Bool) {
        notice = nil
        if on, !Bundle.main.bundlePath.contains("/Applications/") {
            notice = "Move Faders to the Applications folder first, so macOS can find it at login."
            return
        }
        defer {
            if on, SMAppService.mainApp.status == .requiresApproval {
                notice = "Allow Faders under Login Items in System Settings."
                SMAppService.openSystemSettingsLoginItems()
            }
        }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { notice = "Could not change the login setting: \(error.localizedDescription)" }
        launchesAtLogin = SMAppService.mainApp.status == .enabled
    }
}
