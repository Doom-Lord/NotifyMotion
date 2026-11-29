// SPDX-License-Identifier: GPL-3.0-or-later
import CoreAudio
import Foundation

/// One CoreAudio device that has output streams (built-in speakers, HDMI, USB, Bluetooth, AirPlay…).
struct AudioOutputDevice: Equatable, Hashable, Sendable, Identifiable {
    var id: AudioDeviceID
    /// Stable across launches and replugs (`kAudioDevicePropertyDeviceUID`); what settings store.
    var uid: String
    var name: String
    var transport: UInt32

    var transportLabel: String {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: "Built-in"
        case kAudioDeviceTransportTypeUSB: "USB"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "Bluetooth"
        case kAudioDeviceTransportTypeAirPlay: "AirPlay"
        case kAudioDeviceTransportTypeHDMI: "HDMI"
        case kAudioDeviceTransportTypeDisplayPort: "DisplayPort"
        case kAudioDeviceTransportTypeThunderbolt: "Thunderbolt"
        case kAudioDeviceTransportTypeAggregate: "Aggregate"
        case kAudioDeviceTransportTypeVirtual: "Virtual"
        default: "Other"
        }
    }
}

/// Reads CoreAudio's output devices. Every call queries the HAL, so it is safe from any thread
/// (the sound player resolves devices on its own queue). Output scope only: never touches input,
/// so no microphone permission is ever involved.
enum AudioDeviceList {
    static func outputDevices() -> [AudioOutputDevice] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        // built-in speakers first, then by name
        return ids.compactMap(device).sorted { a, b in
            let ab = a.transport == kAudioDeviceTransportTypeBuiltIn, bb = b.transport == kAudioDeviceTransportTypeBuiltIn
            if ab != bb { return ab }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// The device macOS plays to right now (System Settings → Sound → Output).
    static func defaultOutputID() -> AudioDeviceID? {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    static func defaultOutput(in devices: [AudioOutputDevice]? = nil) -> AudioOutputDevice? {
        guard let id = defaultOutputID() else { return nil }
        return (devices ?? outputDevices()).first { $0.id == id } ?? device(id)
    }

    static func device(_ id: AudioDeviceID) -> AudioOutputDevice? {
        guard hasOutputStreams(id), !isHidden(id), let uid = string(id, kAudioDevicePropertyDeviceUID),
              !uid.hasPrefix("CADefaultDeviceAggregate") // CoreAudio's private per-process helper, not a speaker
        else { return nil }
        let name = string(id, kAudioObjectPropertyName) ?? uid
        var transport: UInt32 = 0
        var addr = address(kAudioDevicePropertyTransportType)
        var size = UInt32(MemoryLayout<UInt32>.size)
        _ = AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &transport)
        return AudioOutputDevice(id: id, uid: uid, name: name, transport: transport)
    }

    // MARK: - Private

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func hasOutputStreams(_ id: AudioDeviceID) -> Bool {
        var addr = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr && size > 0
    }

    private static func isHidden(_ id: AudioDeviceID) -> Bool {
        var addr = address(kAudioDevicePropertyIsHidden)
        var hidden: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &hidden) == noErr && hidden != 0
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &value) { p in
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, p)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

/// Calls `onChange` (on the main queue) when devices appear/disappear or the system default changes.
final class AudioDeviceWatcher: @unchecked Sendable {
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue.main
    private var blocks: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice] {
            var addr = AudioDeviceList.address(selector)
            let block: AudioObjectPropertyListenerBlock = { [onChange] _, _ in onChange() }
            if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, block) == noErr {
                blocks.append((addr, block))
            }
        }
    }

    deinit {
        for (addr, block) in blocks {
            var a = addr
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, queue, block)
        }
    }
}

/// Which device a sound goes to (PRD §5): the chosen one when connected, otherwise the system
/// default with a warning; when the chosen one comes back, it is used again.
enum OutputRouting {
    struct Resolution: Equatable, Sendable {
        var device: AudioOutputDevice?
        /// The chosen device is missing and the system default stands in.
        var isFallback: Bool
    }

    /// `wanted` nil = "System default".
    static func resolve(wanted: String?, devices: [AudioOutputDevice], systemDefault: AudioOutputDevice?) -> Resolution {
        if let wanted, let d = devices.first(where: { $0.uid == wanted }) {
            return Resolution(device: d, isFallback: false)
        }
        let fallback = systemDefault ?? devices.first
        return Resolution(device: fallback, isFallback: wanted != nil)
    }

    /// Zone override, else the global choice.
    static func wantedUID(zone: String?, global: String?) -> String? { zone ?? global }
}
