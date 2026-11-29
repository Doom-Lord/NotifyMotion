// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import NotifyMotion

@Suite("UVC")
struct UVCTests {
    @Test func parsesUniqueID() throws {
        let id = try #require(USBCameraID(uniqueID: "0x3130000046d085c"))
        #expect(id == USBCameraID(locationID: 0x0313_0000, vendorID: 0x046D, productID: 0x085C))
        #expect(id.isC922)
        #expect(USBCameraID(uniqueID: "Camo") == nil)
        #expect(USBCameraID(uniqueID: "0x46d085c") == nil) // too short to hold a location
    }

    @Test func controlBitmap() {
        // D10 set (power line frequency) in the second byte
        #expect(UVCProcessingUnit(videoControlInterface: 0, unitID: 3, controls: [0x00, 0x04]).supportsPowerLineFrequency)
        #expect(!UVCProcessingUnit(videoControlInterface: 0, unitID: 3, controls: [0xFF, 0x03]).supportsPowerLineFrequency)
        #expect(!UVCProcessingUnit(videoControlInterface: 0, unitID: 3, controls: [0xFF]).supportsPowerLineFrequency)
    }

    @Test func rejectsDescriptorWithoutProcessingUnit() {
        // config(9) + a plain vendor interface (9)
        let bytes: [UInt8] = [9, 2, 18, 0, 1, 1, 0, 0x80, 250,
                              9, 4, 0, 0, 0, 0xFF, 0, 0, 0]
        #expect(throws: UVCError.noProcessingUnit) { try UVCDescriptorParser.processingUnit(inConfiguration: bytes) }
        #expect(throws: UVCError.noProcessingUnit) { try UVCDescriptorParser.processingUnit(inConfiguration: [0, 0, 0]) }
    }

    @Test func ignoresProcessingUnitOutsideVideoControl() {
        // A CS_INTERFACE/0x05 block after a VideoStreaming (subclass 2) interface is not a PU.
        let bytes: [UInt8] = [9, 2, 28, 0, 1, 1, 0, 0x80, 250,
                              9, 4, 1, 0, 0, 0x0E, 0x02, 0, 0,
                              10, 0x24, 0x05, 3, 1, 0, 0, 2, 0xFF, 0xFF]
        #expect(throws: UVCError.noProcessingUnit) { try UVCDescriptorParser.processingUnit(inConfiguration: bytes) }
    }

    /// Real descriptor captured from a Logitech C922 (VID 046D PID 085C) with `liveC922SetAndReadBack`.
    @Test func parsesCapturedC922Descriptor() throws {
        let url = try #require(Bundle(for: UVCFixtureToken.self).url(forResource: "c922_config_descriptor", withExtension: "bin"))
        let bytes = [UInt8](try Data(contentsOf: url))
        try #require(bytes.count == 2443)
        #expect(bytes[0] == 9 && bytes[1] == 2) // configuration descriptor
        #expect(Int(bytes[2]) | Int(bytes[3]) << 8 == bytes.count) // wTotalLength
        let pu = try UVCDescriptorParser.processingUnit(inConfiguration: bytes)
        #expect(pu.videoControlInterface == 0)
        #expect(pu.unitID == 3)
        #expect(pu.controls == [0x5B, 0x17])
        #expect(pu.supportsPowerLineFrequency)
        // wIndex for SET_CUR/GET_CUR = (unit << 8) | interface
        #expect(UInt16(pu.unitID) << 8 | UInt16(pu.videoControlInterface) == 0x0300)
    }

    /// Hardware check, runs only when a C922 is plugged in (skipped in CI): reads the descriptor,
    /// sets 50 Hz, reads it back.
    @Test(.enabled(if: WebcamDevices.list().contains { $0.isC922 }))
    func liveC922SetAndReadBack() throws {
        let device = try #require(WebcamDevices.list().first { $0.isC922 })
        let uvc = try UVCControl(cameraID: #require(device.usb))
        print("C922 configuration descriptor (\(uvc.configurationDescriptor.count) bytes): \(uvc.configurationDescriptor.hexString)")
        #expect(uvc.processingUnit.supportsPowerLineFrequency)
        #expect(try uvc.applyPowerLineFrequency(.hz60) == .hz60)
        #expect(try uvc.applyPowerLineFrequency(.hz50) == .hz50)
        #expect(try uvc.powerLineFrequency() == .hz50)
    }
}

private final class UVCFixtureToken {}
