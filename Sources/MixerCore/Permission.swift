import Foundation

/// System audio capture consent.
///
/// There is no public way to read it: with consent missing, taps are created normally but deliver silence, which
/// for a muting tap means the app goes quiet. So this asks TCC directly. If those private symbols ever go away the
/// status is `.unknown`, and the engine carries on as if allowed.
public enum CapturePermission: Equatable, Sendable {
    case granted, denied, notDetermined, unknown

    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_NOW)

    public static var current: CapturePermission {
        typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
        guard let handle, let symbol = dlsym(handle, "TCCAccessPreflight") else { return .unknown }
        switch unsafeBitCast(symbol, to: Preflight.self)(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .notDetermined
        }
    }

    public static func request(_ completion: @escaping @Sendable (Bool) -> Void) {
        typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
        guard let handle, let symbol = dlsym(handle, "TCCAccessRequest") else { return completion(true) }
        unsafeBitCast(symbol, to: Request.self)(service, nil, completion)
    }
}
