import CoreAudio
import Foundation
import RenderCore

public struct AudioError: Error, CustomStringConvertible {
    public let operation: String
    public let status: OSStatus

    public var description: String {
        let n = UInt32(bitPattern: status)
        let bytes = [24, 16, 8, 0].map { UInt8((n >> UInt32($0)) & 0xff) }
        let code = bytes.allSatisfy { (32...126).contains($0) } ? "'\(String(decoding: bytes, as: UTF8.self))'" : "\(status)"
        return "\(operation) failed (\(code))"
    }
}

func check(_ status: OSStatus, _ operation: @autoclosure () -> String) throws {
    if status != noErr { throw AudioError(operation: operation(), status: status) }
}

/// Thin typed access to Core Audio HAL object properties.
extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    func has(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Bool {
        var a = Self.address(selector, scope)
        return AudioObjectHasProperty(self, &a)
    }

    func isSettable(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Bool {
        var a = Self.address(selector, scope)
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(self, &a, &settable) == noErr && settable.boolValue
    }

    /// For plain-data values only.
    func get<T>(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                default value: T) -> T? {
        var a = Self.address(selector, scope)
        var size = UInt32(MemoryLayout<T>.size)
        var out = value
        let status = withUnsafeMutablePointer(to: &out) { AudioObjectGetPropertyData(self, &a, 0, nil, &size, $0) }
        return status == noErr ? out : nil
    }

    func set<T>(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                to value: T) throws {
        var a = Self.address(selector, scope)
        var v = value
        let status = withUnsafeMutablePointer(to: &v) {
            AudioObjectSetPropertyData(self, &a, 0, nil, UInt32(MemoryLayout<T>.size), $0)
        }
        try check(status, "Setting an audio property")
    }

    func getObject<T: AnyObject>(_ selector: AudioObjectPropertySelector, as type: T.Type) -> T? {
        var a = Self.address(selector)
        var size = UInt32(MemoryLayout<Unmanaged<AnyObject>?>.size)
        var out: Unmanaged<AnyObject>?
        let status = withUnsafeMutablePointer(to: &out) { AudioObjectGetPropertyData(self, &a, 0, nil, &size, $0) }
        guard status == noErr else { return nil }
        return out?.takeRetainedValue() as? T
    }

    func getString(_ selector: AudioObjectPropertySelector) -> String? {
        getObject(selector, as: NSString.self) as String?
    }

    func getIDs(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var a = Self.address(selector, scope)
        // The list can change between the two calls, so retry on a size mismatch.
        for _ in 0..<3 {
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(self, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
            var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
            if AudioObjectGetPropertyData(self, &a, 0, nil, &size, &ids) == noErr {
                return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
            }
        }
        return []
    }
}

/// Keeps a property listener registered for as long as it is alive.
final class PropertyListener {
    private let object: AudioObjectID
    private let address: AudioObjectPropertyAddress
    private let queue: DispatchQueue
    private let token: UnsafeMutableRawPointer?

    init(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
         queue: DispatchQueue, handler: @escaping () -> Void) {
        self.object = object
        self.address = AudioObjectID.address(selector, scope)
        self.queue = queue
        self.token = fr_listener_add(object, address, queue, handler)
    }

    deinit { fr_listener_remove(object, address, queue, token) }
}
