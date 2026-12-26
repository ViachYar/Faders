import CoreAudio
import Foundation

/// Battery levels of connected Bluetooth audio devices.
///
/// They come from `system_profiler`, which unlike the Bluetooth frameworks needs no permission from the user.
public struct HeadphoneInfo: Equatable, Sendable {
    public var left: Int?, right: Int?, charger: Int?, single: Int?

    /// Such as "Buds 58%, case 26%". Nil when the device reports nothing.
    public var summary: String? {
        var parts: [String] = []
        if let left, let right, abs(left - right) > 5 { parts += ["Left \(left)%", "right \(right)%"] }
        else if let buds = [left, right].compactMap({ $0 }).min() { parts.append("Buds \(buds)%") }
        else if let single { parts.append("Battery \(single)%") }
        if let charger { parts.append(parts.isEmpty ? "Case \(charger)%" : "case \(charger)%") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// Keyed by address as Core Audio writes it, "AA-BB-CC-DD-EE-FF". Takes about 0.1 s, so call it off the main thread.
    public static func read() -> [String: HeadphoneInfo] {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPBluetoothDataType", "-json"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return parse(data)
    }

    static func parse(_ data: Data) -> [String: HeadphoneInfo] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sections = root["SPBluetoothDataType"] as? [[String: Any]] else { return [:] }
        var result: [String: HeadphoneInfo] = [:]
        for case let device as [String: Any] in sections.flatMap({ $0["device_connected"] as? [[String: Any]] ?? [] }).flatMap(\.values) {
            guard let address = device["device_address"] as? String else { continue }
            func level(_ key: String) -> Int? { (device["device_batteryLevel" + key] as? String).flatMap { Int($0.filter(\.isNumber)) } }
            result[address.uppercased().replacingOccurrences(of: ":", with: "-")] =
                HeadphoneInfo(left: level("Left"), right: level("Right"), charger: level("Case"), single: level("Main"))
        }
        return result
    }
}

extension AudioDevice {
    /// The device's Bluetooth address, when it has one.
    public var bluetoothAddress: String? {
        guard isBluetooth else { return nil }
        return uid.split(separator: ":").first.map { $0.uppercased() }
    }

    public var isBluetooth: Bool { [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(transport) }
    public var isAirPods: Bool { isBluetooth && name.localizedCaseInsensitiveContains("AirPods") }

    /// SF Symbol name.
    public var symbol: String {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: name.localizedCaseInsensitiveContains("headphone") ? "headphones" : "laptopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: isAirPods ? "airpods.gen3" : "headphones"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: "display"
        case kAudioDeviceTransportTypeAirPlay: "airplayaudio"
        case kAudioDeviceTransportTypeAggregate: "hifispeaker.2"
        default: "hifispeaker"
        }
    }
}
