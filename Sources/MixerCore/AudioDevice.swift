import AudioToolbox
import CoreAudio
import Foundation

/// One side of a device: AirPods, for example, are an output and separately an input.
public struct AudioDevice: Identifiable, Hashable, Sendable {
    public enum Direction: Sendable {
        case output, input
        var scope: AudioObjectPropertyScope { self == .output ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput }
        var defaultSelector: AudioObjectPropertySelector {
            self == .output ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice
        }
    }

    public let id: AudioObjectID
    public let uid: String
    public let name: String
    public let transport: UInt32
    public let direction: Direction

    init?(_ id: AudioObjectID, _ direction: Direction = .output) {
        guard id != kAudioObjectUnknown, let uid = id.getString(kAudioDevicePropertyDeviceUID) else { return nil }
        self.id = id
        self.uid = uid
        self.name = id.getString(kAudioObjectPropertyName) ?? uid
        self.transport = id.get(kAudioDevicePropertyTransportType, default: UInt32(0)) ?? 0
        self.direction = direction
    }

    public static func current(_ direction: Direction = .output) -> AudioDevice? {
        AudioObjectID.system.get(direction.defaultSelector, default: AudioObjectID(0)).flatMap { AudioDevice($0, direction) }
    }

    /// Devices the user could pick in System Settings.
    public static func all(_ direction: Direction = .output) -> [AudioDevice] {
        AudioObjectID.system.getIDs(kAudioHardwarePropertyDevices)
            .filter { !$0.getIDs(kAudioDevicePropertyStreams, direction.scope).isEmpty }
            .filter { ($0.get(kAudioDevicePropertyIsHidden, default: UInt32(0)) ?? 0) == 0 }
            .filter { ($0.get(kAudioDevicePropertyDeviceCanBeDefaultDevice, direction.scope, default: UInt32(1)) ?? 1) != 0 }
            .compactMap { AudioDevice($0, direction) }
            .filter { !$0.uid.hasPrefix(TapSession.uidPrefix) }
    }

    public func makeDefault() throws { try AudioObjectID.system.set(direction.defaultSelector, to: id) }

    // MARK: Volume

    private static let mainVolume = kAudioHardwareServiceDeviceProperty_VirtualMainVolume

    /// Nil where the device has no software volume, as with many HDMI displays.
    public var volume: Double? {
        guard id.isSettable(Self.mainVolume, direction.scope) else { return nil }
        return id.get(Self.mainVolume, direction.scope, default: Float32(0)).map(Double.init)
    }

    public var isMuted: Bool { (id.get(kAudioDevicePropertyMute, direction.scope, default: UInt32(0)) ?? 0) != 0 }
    public var canMute: Bool { id.isSettable(kAudioDevicePropertyMute, direction.scope) }

    public func setVolume(_ value: Double) { try? id.set(Self.mainVolume, direction.scope, to: Float32(min(max(value, 0), 1))) }
    public func setMuted(_ muted: Bool) { try? id.set(kAudioDevicePropertyMute, direction.scope, to: UInt32(muted ? 1 : 0)) }
}

/// Watches the devices of one direction and the current one's volume, calling back on the main queue.
public final class AudioDeviceMonitor {
    private let direction: AudioDevice.Direction
    private var systemListeners: [PropertyListener] = []
    private var deviceListeners: [PropertyListener] = []
    private let onDevices: () -> Void
    private let onVolume: () -> Void

    public init(_ direction: AudioDevice.Direction, onDevices: @escaping () -> Void, onVolume: @escaping () -> Void) {
        self.direction = direction
        self.onDevices = onDevices
        self.onVolume = onVolume
        listen()
    }

    private func listen() {
        systemListeners = [direction.defaultSelector, kAudioHardwarePropertyDevices, kAudioHardwarePropertyServiceRestarted].map {
            selector in PropertyListener(.system, selector, queue: .main) { [weak self] in
                if selector == kAudioHardwarePropertyServiceRestarted { self?.listen() } // it forgets every listener
                self?.watchCurrentDevice()
                self?.onDevices()
            }
        }
        watchCurrentDevice()
    }

    private func watchCurrentDevice() {
        guard let device = AudioDevice.current(direction) else { return deviceListeners = [] }
        deviceListeners = [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute].map {
            PropertyListener(device.id, $0, scope: direction.scope, queue: .main) { [weak self] in self?.onVolume() }
        }
    }
}
