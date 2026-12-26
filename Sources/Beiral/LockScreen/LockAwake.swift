import Foundation
import IOKit.pwr_mgt

/// Prevent the display from sleeping due to inactivity while requested. Closing the lid still puts the Mac to
/// sleep.
@MainActor
final class LockAwake {
    private var assertion = IOPMAssertionID(0)
    private(set) var isHeld = false

    func set(_ on: Bool) {
        guard on != isHeld else { return }
        if on {
            isHeld = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "Beiral: lock screen" as CFString, &assertion) == kIOReturnSuccess
        } else {
            IOPMAssertionRelease(assertion)
            isHeld = false
        }
    }
}
