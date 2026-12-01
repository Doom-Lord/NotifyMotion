// SPDX-License-Identifier: GPL-3.0-or-later
// Test helper (not shipped): adds or removes a public CoreAudio aggregate output device that wraps
// the built-in speakers, so "speaker unplugged → fallback → replugged" can be tested without hardware.
// Usage: swift tools/fake_speaker/fake_speaker.swift add|remove [name]
import CoreAudio
import Foundation

let uid = "com.doomlord.NotifyMotion.fake-speaker"
let args = CommandLine.arguments
let name = args.count > 2 ? args[2] : "NM Test Speaker"

func prop(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ value: inout UInt32) -> OSStatus {
    var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value)
}

func devices() -> [AudioDeviceID] {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
    return ids
}

func uidOf(_ id: AudioDeviceID) -> String? {
    var s: Unmanaged<CFString>?
    return withUnsafeMutablePointer(to: &s) { p -> String? in
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<CFString?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, p) == noErr, let v = p.pointee else { return nil }
        return v.takeRetainedValue() as String
    }
}

switch args.count > 1 ? args[1] : "" {
case "add":
    guard let builtIn = devices().first(where: { var t: UInt32 = 0; _ = prop($0, kAudioDevicePropertyTransportType, &t); return t == kAudioDeviceTransportTypeBuiltIn && uidOf($0) != nil }),
          let sub = uidOf(builtIn) else { fatalError("no built-in output") }
    let desc: [String: Any] = [kAudioAggregateDeviceUIDKey: uid, kAudioAggregateDeviceNameKey: name, kAudioAggregateDeviceIsPrivateKey: 0,
                               kAudioAggregateDeviceMainSubDeviceKey: sub, kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: sub]]]
    var id = AudioDeviceID(0)
    let st = AudioHardwareCreateAggregateDevice(desc as CFDictionary, &id)
    print(st == noErr ? "added \(name) (\(uid)) id \(id) wrapping \(sub)" : "failed \(st)")
case "remove":
    guard let id = devices().first(where: { uidOf($0) == uid }) else { print("not present"); exit(0) }
    let st = AudioHardwareDestroyAggregateDevice(id)
    print(st == noErr ? "removed \(uid)" : "failed \(st)")
default:
    print("usage: fake_speaker.swift add|remove [name]")
}
