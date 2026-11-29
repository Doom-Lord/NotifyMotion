// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import IOKit.pwr_mgt

/// Keeps the Mac from idle-sleeping while armed (PRD §7). The display may still sleep.
/// `PreventUserIdleSystemSleep` needs no entitlement and no permission; it shows up in
/// `pmset -g assertions` under the reason below.
final class PowerAssertion {
    static let reason = "NotifyMotion is armed and watching the camera"

    private var id: IOPMAssertionID = 0
    private(set) var isHeld = false

    /// Takes or releases the assertion. Returns false if IOKit refused.
    @discardableResult
    func set(_ on: Bool) -> Bool {
        if on == isHeld { return true }
        if on {
            var newID: IOPMAssertionID = 0
            let r = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                Self.reason as CFString, &newID)
            guard r == kIOReturnSuccess else {
                Log.app.error("power assertion failed: \(r, privacy: .public)")
                return false
            }
            id = newID
            isHeld = true
            Log.app.notice("power assertion on (system won't idle-sleep while armed)")
        } else {
            IOPMAssertionRelease(id)
            id = 0
            isHeld = false
            Log.app.notice("power assertion off")
        }
        return true
    }

    deinit { if isHeld { IOPMAssertionRelease(id) } }
}
