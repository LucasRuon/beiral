import AppKit

/// Intercepta as teclas de volume, mudo e brilho (eventos de sistema) com um CGEventTap.
/// Exige a permissão de Acessibilidade; sem ela `start()` não faz nada.
@MainActor
final class MediaKeyTap {
    enum Code: Int { case volumeUp = 0, volumeDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7 }
    struct Key {
        let code: Code
        let isDown: Bool
        /// ⇧⌥ juntos: passos de 1/4 do normal.
        let fine: Bool
        /// ⇧ sozinho: inverte o som de volume neste toque.
        var shift = false
    }

    /// Devolve true para consumir o evento.
    var onKey: ((Key) -> Bool)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    var isRunning: Bool { tap != nil }

    /// O macOS pode desligar a interceptação sem avisar (repouso, lentidão): religa ou recria.
    func revive() {
        guard let port = tap else { return }
        if CFMachPortIsValid(port), CGEvent.tapIsEnabled(tap: port) { return }
        stop()
        start()
    }

    func start() {
        guard tap == nil else { return }
        let mask = CGEventMask(1) << 14 // NX_SYSDEFINED
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<MediaKeyTap>.fromOpaque(refcon).takeUnretainedValue()
            return MainActor.assumeIsolated { me.handle(type: type, event: event) }
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        source = src
    }

    func stop() {
        guard let port = tap else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(port)
        tap = nil
        source = nil
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        guard type.rawValue == 14, let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else { return pass }
        let data1 = ns.data1
        guard let code = Code(rawValue: (data1 & 0xFFFF0000) >> 16) else { return pass }
        let flags = event.flags
        // ⌘ e ⌃ com as teclas de mídia têm outros significados no sistema.
        if flags.contains(.maskCommand) || flags.contains(.maskControl) { return pass }
        let isDown = ((data1 & 0xFF00) >> 8) == 0xA
        let fine = flags.contains(.maskShift) && flags.contains(.maskAlternate)
        // ⌥ sozinho no brilho/volume abre os Ajustes do Sistema: deixa passar.
        if flags.contains(.maskAlternate) && !fine { return pass }
        let consumed = onKey?(Key(code: code, isDown: isDown, fine: fine, shift: flags.contains(.maskShift) && !fine)) ?? false
        return consumed ? nil : pass
    }
}
