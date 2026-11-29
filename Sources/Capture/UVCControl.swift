// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import IOKit
import IOKit.usb

/// What the configuration descriptor tells us about a UVC camera's Processing Unit.
struct UVCProcessingUnit: Equatable, Sendable {
    /// `bInterfaceNumber` of the VideoControl interface (low byte of wIndex).
    let videoControlInterface: UInt8
    /// `bUnitID` of the Processing Unit (high byte of wIndex).
    let unitID: UInt8
    /// `bmControls` bitmap (little-endian bytes).
    let controls: [UInt8]

    /// bmControls D10 = Power Line Frequency (UVC 1.1/1.5 Table 4-8).
    var supportsPowerLineFrequency: Bool { Self.bit(10, in: controls) }

    static func bit(_ n: Int, in bytes: [UInt8]) -> Bool {
        n / 8 < bytes.count && bytes[n / 8] & (1 << UInt8(n % 8)) != 0
    }
}

enum UVCError: Error, Equatable, LocalizedError {
    case badUniqueID(String)
    case deviceNotFound
    case noProcessingUnit
    case powerLineNotSupported
    case descriptorUnavailable
    case io(String, Int32)
    case unexpectedValue(UInt8)

    var errorDescription: String? {
        switch self {
        case .badUniqueID(let id): "Not a USB camera ID: \(id)"
        case .deviceNotFound: "USB device not found"
        case .noProcessingUnit: "Camera has no UVC Processing Unit"
        case .powerLineNotSupported: "Camera has no anti-flicker (power line frequency) control"
        case .descriptorUnavailable: "Could not read the USB configuration descriptor"
        case .io(let what, let code): "\(what) failed (IOReturn 0x\(String(UInt32(bitPattern: code), radix: 16)))"
        case .unexpectedValue(let v): "Camera returned an unknown power line value \(v)"
        }
    }
}

enum UVCDescriptorParser {
    static let interfaceDescriptor: UInt8 = 0x04
    static let csInterface: UInt8 = 0x24
    static let videoClass: UInt8 = 0x0E
    static let videoControlSubclass: UInt8 = 0x01
    static let vcProcessingUnit: UInt8 = 0x05

    /// Walks a full configuration descriptor (as returned by GET_DESCRIPTOR(CONFIGURATION)) and
    /// returns the first Processing Unit inside a VideoControl interface.
    static func processingUnit(inConfiguration bytes: [UInt8]) throws(UVCError) -> UVCProcessingUnit {
        var i = 0
        var currentInterface: UInt8?
        var inVideoControl = false
        while i + 2 <= bytes.count {
            let length = Int(bytes[i])
            guard length >= 2, i + length <= bytes.count else { break } // malformed tail
            let type = bytes[i + 1]
            if type == interfaceDescriptor, length >= 9 {
                currentInterface = bytes[i + 2]
                inVideoControl = bytes[i + 5] == videoClass && bytes[i + 6] == videoControlSubclass
            } else if type == csInterface, inVideoControl, length >= 8, bytes[i + 2] == vcProcessingUnit,
                      let interface = currentInterface {
                let controlSize = Int(bytes[i + 7])
                let end = min(i + 8 + controlSize, i + length)
                return UVCProcessingUnit(
                    videoControlInterface: interface,
                    unitID: bytes[i + 3],
                    controls: Array(bytes[(i + 8)..<end])
                )
            }
            i += length
        }
        throw .noProcessingUnit
    }
}

/// USB identity encoded in `AVCaptureDevice.uniqueID` for UVC cameras on macOS:
/// `0x` + locationID (hex, variable length) + VID (4 hex) + PID (4 hex), e.g. `0x3130000046d085c`.
struct USBCameraID: Equatable, Sendable {
    let locationID: UInt32
    let vendorID: UInt16
    let productID: UInt16

    init?(uniqueID: String) {
        guard uniqueID.hasPrefix("0x") else { return nil }
        let hex = uniqueID.dropFirst(2)
        guard hex.count > 8, hex.count <= 16, let value = UInt64(hex, radix: 16) else { return nil }
        productID = UInt16(value & 0xFFFF)
        vendorID = UInt16((value >> 16) & 0xFFFF)
        locationID = UInt32(truncatingIfNeeded: value >> 32)
    }

    init(locationID: UInt32, vendorID: UInt16, productID: UInt16) {
        self.locationID = locationID
        self.vendorID = vendorID
        self.productID = productID
    }

    static let logitechVendor: UInt16 = 0x046D
    static let c922Product: UInt16 = 0x085C
    var isC922: Bool { vendorID == Self.logitechVendor && productID == Self.c922Product }

    var description: String {
        String(format: "VID 0x%04X PID 0x%04X location 0x%08X", vendorID, productID, locationID)
    }
}

/// Sends UVC class requests on a camera's default control pipe through IOKit (needs only the
/// `com.apple.security.device.usb` entitlement; the device is not opened or seized, so the
/// system UVC driver keeps streaming).
final class UVCControl {
    static let setCur: UInt8 = 0x01
    static let getCur: UInt8 = 0x81
    static let puPowerLineFrequencyControl: UInt8 = 0x05

    let cameraID: USBCameraID
    let processingUnit: UVCProcessingUnit
    private let device: UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface650>>
    /// Raw configuration descriptor, for diagnostics / test fixtures.
    let configurationDescriptor: [UInt8]

    init(cameraID: USBCameraID) throws(UVCError) {
        self.cameraID = cameraID
        let service = try Self.findService(cameraID)
        defer { IOObjectRelease(service) }
        device = try Self.deviceInterface(for: service)
        do {
            configurationDescriptor = try Self.configurationDescriptor(device)
            processingUnit = try UVCDescriptorParser.processingUnit(inConfiguration: configurationDescriptor)
        } catch {
            _ = device.pointee.pointee.Release(device)
            throw error
        }
    }

    deinit {
        _ = device.pointee.pointee.Release(device)
    }

    func powerLineFrequency() throws(UVCError) -> PowerLineFrequency {
        guard processingUnit.supportsPowerLineFrequency else { throw .powerLineNotSupported }
        var value: UInt8 = 0xFF
        try request(type: 0xA1, request: Self.getCur, selector: Self.puPowerLineFrequencyControl, data: &value, "GET_CUR")
        guard let f = PowerLineFrequency(uvcValue: value) else { throw .unexpectedValue(value) }
        return f
    }

    func setPowerLineFrequency(_ f: PowerLineFrequency) throws(UVCError) {
        guard processingUnit.supportsPowerLineFrequency else { throw .powerLineNotSupported }
        var value = f.uvcValue
        try request(type: 0x21, request: Self.setCur, selector: Self.puPowerLineFrequencyControl, data: &value, "SET_CUR")
    }

    /// SET_CUR then GET_CUR; returns what the camera reports afterwards.
    func applyPowerLineFrequency(_ f: PowerLineFrequency) throws(UVCError) -> PowerLineFrequency {
        try setPowerLineFrequency(f)
        return try powerLineFrequency()
    }

    // MARK: - IOKit plumbing

    private func request(type: UInt8, request: UInt8, selector: UInt8, data: inout UInt8, _ what: String) throws(UVCError) {
        var kr: IOReturn = kIOReturnSuccess
        withUnsafeMutablePointer(to: &data) { ptr in
            var req = IOUSBDevRequestTO(
                bmRequestType: type,
                bRequest: request,
                wValue: UInt16(selector) << 8,
                wIndex: UInt16(processingUnit.unitID) << 8 | UInt16(processingUnit.videoControlInterface),
                wLength: 1,
                pData: UnsafeMutableRawPointer(ptr),
                wLenDone: 0,
                noDataTimeout: 1000,
                completionTimeout: 1000
            )
            kr = device.pointee.pointee.DeviceRequestTO(device, &req)
        }
        guard kr == kIOReturnSuccess else { throw .io(what, kr) }
    }

    private static func findService(_ id: USBCameraID) throws(UVCError) -> io_service_t {
        guard let matching = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary? else { throw .deviceNotFound }
        matching["idVendor"] = Int(id.vendorID)
        matching["idProduct"] = Int(id.productID)
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { throw .deviceNotFound }
        defer { IOObjectRelease(iterator) }
        var fallback: io_service_t = 0
        while case let service = IOIteratorNext(iterator), service != 0 {
            let location = (IORegistryEntryCreateCFProperty(service, "locationID" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber)?.uint32Value
            if location == id.locationID {
                if fallback != 0 { IOObjectRelease(fallback) }
                return service
            }
            if fallback == 0 { fallback = service } else { IOObjectRelease(service) }
        }
        // Same VID/PID but the location didn't match (e.g. ID format changed): use the only one.
        if fallback != 0 { return fallback }
        throw .deviceNotFound
    }

    private static func deviceInterface(for service: io_service_t) throws(UVCError) -> UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface650>> {
        var plugin: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        let kr = IOCreatePlugInInterfaceForService(service, USBUUID.deviceUserClientType, USBUUID.cfPlugInInterface, &plugin, &score)
        guard kr == kIOReturnSuccess, let plugin, let pluginInterface = plugin.pointee else {
            throw .io("IOCreatePlugInInterfaceForService", kr)
        }
        defer { _ = pluginInterface.pointee.Release(plugin) }
        var raw: LPVOID?
        let hr = pluginInterface.pointee.QueryInterface(plugin, CFUUIDGetUUIDBytes(USBUUID.deviceInterface650), &raw)
        guard hr == S_OK, let raw else { throw .io("QueryInterface(IOUSBDeviceInterface650)", hr) }
        return raw.assumingMemoryBound(to: UnsafeMutablePointer<IOUSBDeviceInterface650>.self)
    }

    private static func configurationDescriptor(_ device: UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface650>>) throws(UVCError) -> [UInt8] {
        var desc: IOUSBConfigurationDescriptorPtr?
        let kr = device.pointee.pointee.GetConfigurationDescriptorPtr(device, 0, &desc)
        guard kr == kIOReturnSuccess, let desc else { throw .io("GetConfigurationDescriptorPtr", kr) }
        let total = Int(UInt16(littleEndian: desc.pointee.wTotalLength))
        guard total >= 9 else { throw .descriptorUnavailable }
        return Array(UnsafeRawBufferPointer(start: UnsafeRawPointer(desc), count: total))
    }
}

/// The IOKit plug-in UUIDs are C macros, which Swift doesn't import (values from IOUSBLib.h / IOCFPlugIn.h).
private enum USBUUID {
    static var deviceUserClientType: CFUUID { CFUUIDGetConstantUUIDWithBytes(nil,
        0x9D, 0xC7, 0xB7, 0x80, 0x9E, 0xC0, 0x11, 0xD4, 0xA5, 0x4F, 0x00, 0x0A, 0x27, 0x05, 0x28, 0x61)! }
    static var cfPlugInInterface: CFUUID { CFUUIDGetConstantUUIDWithBytes(nil,
        0xC2, 0x44, 0xE8, 0x58, 0x10, 0x9C, 0x11, 0xD4, 0x91, 0xD4, 0x00, 0x50, 0xE4, 0xC6, 0x42, 0x6F)! }
    static var deviceInterface650: CFUUID { CFUUIDGetConstantUUIDWithBytes(nil,
        0x4A, 0xAC, 0x1B, 0x2E, 0x24, 0xC2, 0x47, 0x6A, 0x96, 0x4D, 0x91, 0x33, 0x35, 0x34, 0xF2, 0xCC)! }
}
