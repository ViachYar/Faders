import AppKit
import CoreAudio
import Foundation

/// The user-visible app that an audio process belongs to.
public struct AppIdentity: Hashable, Sendable {
    /// Bundle identifier where there is one, otherwise a path or process name. Settings are stored under it.
    public let id: String
    public let name: String
    public let bundlePath: String?

    static let systemSounds = AppIdentity(id: "com.apple.systemsoundserverd", name: "System Sounds", bundlePath: nil)
}

extension AppIdentity {
    /// The id its sound is listed under, which for a helper or nested app is that of the app around it.
    public static func id(of app: NSRunningApplication) -> String? {
        AppResolver.resolve(pid: app.processIdentifier, bundleID: app.bundleIdentifier)?.id
    }
}

enum AppResolver {
    private typealias ResponsiblePID = @convention(c) (pid_t) -> pid_t
    private static let responsiblePID: ResponsiblePID? = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                                                               "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: ResponsiblePID.self) }

    /// Call audio breaks when replayed (echo cancellation, system ducking), and screen recording is not an app.
    private static let ignored: Set<String> = ["com.apple.avconferenced", "com.apple.replayd"]

    static func resolve(pid: pid_t, bundleID: String?) -> AppIdentity? {
        if let bundleID, ignored.contains(bundleID) { return nil }
        let ownPath = executablePath(pid)
        // A game started from a launcher is its own app, even though macOS holds the launcher responsible.
        if NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular, let ownPath, let app = outermostApp(in: ownPath) {
            return identity(app: app)
        }
        // Safari's sound comes from a system WebKit process, so ask which app is responsible for it first.
        if let owner = responsiblePID?(pid), owner > 0, let path = executablePath(owner), let app = outermostApp(in: path) {
            return identity(app: app)
        }
        if let ownPath, let app = outermostApp(in: ownPath) { return identity(app: app) }
        if bundleID == "com.apple.systemsoundserverd" || ownPath?.hasSuffix("/systemsoundserverd") == true {
            return .systemSounds
        }
        guard let ownPath else { return nil }
        let name = (ownPath as NSString).lastPathComponent
        let id = bundleID.flatMap { $0.isEmpty ? nil : $0 } ?? ownPath
        return AppIdentity(id: id, name: name, bundlePath: nil)
    }

    /// "/Applications/A.app/Contents/Helpers/B.app/Contents/MacOS/B" gives "/Applications/A.app".
    static func outermostApp(in path: String) -> String? {
        var result = ""
        for part in (path as NSString).pathComponents.dropLast() {
            result = (result as NSString).appendingPathComponent(part)
            if part.lowercased().hasSuffix(".app") { return result }
        }
        return nil
    }

    private static func identity(app path: String) -> AppIdentity {
        let bundle = Bundle(path: path)
        let fallback = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let name = (bundle?.localizedInfoDictionary?["CFBundleDisplayName"] ?? bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName")
            ?? bundle?.object(forInfoDictionaryKey: "CFBundleName")) as? String
        return AppIdentity(id: bundle?.bundleIdentifier ?? path, name: name.flatMap { $0.isEmpty ? nil : $0 } ?? fallback, bundlePath: path)
    }

    private static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }
}
