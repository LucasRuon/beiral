import Foundation
import IOKit.pwr_mgt

/// Impede a tela de apagar por inatividade enquanto for pedido. Fechar a tampa continua pondo o Mac para dormir.
@MainActor
final class LockAwake {
    private var assertion = IOPMAssertionID(0)
    private(set) var isHeld = false

    func set(_ on: Bool) {
        guard on != isHeld else { return }
        if on {
            isHeld = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "Beiral: tela de bloqueio" as CFString, &assertion) == kIOReturnSuccess
        } else {
            IOPMAssertionRelease(assertion)
            isHeld = false
        }
    }
}
