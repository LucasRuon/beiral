import AppKit
import ScreenCaptureKit

/// O único capturador do app: telas, janelas e recortes. Portado do Printou.
struct ScreenSnapshot {
    let screen: NSScreen
    let image: CGImage
    /// Pixels por ponto.
    var scale: CGFloat { CGFloat(image.width) / screen.frame.width }
}

struct WindowInfo: Equatable {
    let id: CGWindowID
    /// Coordenadas globais do Quartz.
    let frame: CGRect
    let ownerName: String
    let title: String
    let isPanel: Bool

    static func frontmost(in windows: [WindowInfo], at point: CGPoint) -> WindowInfo? {
        windows.first { $0.frame.contains(point) }
    }

    func visibleRect(on screen: CGRect) -> CGRect {
        frame.intersection(screen).offsetBy(dx: -screen.minX, dy: -screen.minY)
    }
}

/// O ponteiro no momento da captura, para desenhá-lo sobre a tela congelada.
struct CaptureCursor {
    /// Coordenadas globais do Quartz.
    let position: CGPoint
    let hotSpot: CGPoint
    let size: CGSize
    let image: CGImage

    @MainActor static func current() -> CaptureCursor? {
        let point = NSEvent.mouseLocation
        let cursor = NSCursor.currentSystem ?? .arrow
        guard let image = cursor.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return CaptureCursor(position: CGPoint(x: point.x, y: NSScreen.primaryHeight - point.y),
                             hotSpot: cursor.hotSpot, size: cursor.image.size, image: image)
    }
}

enum CaptureError: LocalizedError {
    case displayNotFound, windowNotFound, cropFailed, encodingFailed

    var errorDescription: String? {
        switch self {
        case .displayNotFound: String(localized: "Couldn’t find the display to capture.")
        case .windowNotFound: String(localized: "The window is no longer available.")
        case .cropFailed: String(localized: "Couldn’t crop the image.")
        case .encodingFailed: String(localized: "Couldn’t write the image.")
        }
    }
}

enum ScreenCapture {
    static func content() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    /// As janelas que não devem aparecer na captura: o notch e as peças da própria captura.
    @MainActor static func ownChrome() -> Set<CGWindowID> {
        Set(NSApp.windows.filter { $0.isVisible && ($0 is NotchPanel || $0 is CaptureChromePanel) && $0.windowNumber > 0 }
            .map { CGWindowID($0.windowNumber) })
    }

    /// Uma tela (ou um trecho dela, em pontos a partir do alto).
    static func snapshot(screen: NSScreen, content: SCShareableContent, excluding: Set<CGWindowID>, sourceRect: CGRect? = nil,
                         showsCursor: Bool = false, sRGB: Bool = true) async throws -> CGImage {
        guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else { throw CaptureError.displayNotFound }
        let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { excluding.contains($0.windowID) })
        let scale = CGFloat(filter.pointPixelScale)
        let rect = sourceRect ?? CGRect(origin: .zero, size: filter.contentRect.size)
        let config = SCStreamConfiguration()
        if let sourceRect { config.sourceRect = sourceRect }
        config.width = max(1, Int((rect.width * scale).rounded()))
        config.height = max(1, Int((rect.height * scale).rounded()))
        config.showsCursor = showsCursor
        config.captureResolution = .best
        if sRGB { config.colorSpaceName = CGColorSpace.sRGB }
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Uma foto de cada tela, ao mesmo tempo, na ordem de `screens`.
    static func snapshotAll(screens: [NSScreen], content: SCShareableContent, excluding: Set<CGWindowID>,
                            sRGB: Bool) async throws -> [ScreenSnapshot] {
        nonisolated(unsafe) let list = screens // a foto só lê o número da tela
        let images = try await withThrowingTaskGroup(of: (Int, CGImage).self) { group in
            for i in list.indices {
                group.addTask { (i, try await snapshot(screen: list[i], content: content, excluding: excluding, sRGB: sRGB)) }
            }
            var results = [Int: CGImage]()
            for try await (i, image) in group { results[i] = image }
            return results
        }
        return screens.indices.compactMap { i in images[i].map { ScreenSnapshot(screen: screens[i], image: $0) } }
    }

    /// O recorte (ou a tela toda) a partir da foto congelada; sem congelar, `live` tira uma nova.
    static func selectionImage(initial: CGImage, frame: CGRect, freeze: Bool, rect: CGRect?, cursor: CaptureCursor?,
                               live: (CGRect?) async throws -> CGImage) async throws -> CGImage {
        guard freeze else { return try await live(rect) }
        let scale = CGFloat(initial.width) / frame.width
        if let rect {
            // Copia o recorte: uma subimagem seguraria a foto da tela inteira na memória.
            guard !rect.isEmpty, let crop = initial.cropping(to: rect.scaled(scale).integral), let space = crop.colorSpace,
                  let ctx = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: crop.bitsPerComponent,
                                      bytesPerRow: 0, space: space, bitmapInfo: crop.bitmapInfo.rawValue) else {
                throw CaptureError.cropFailed
            }
            ctx.setBlendMode(.copy)
            ctx.draw(crop, in: CGRect(origin: .zero, size: crop.pixelSize))
            guard let result = ctx.makeImage() else { throw CaptureError.cropFailed }
            return result
        }
        guard let cursor, frame.contains(cursor.position) else { return initial }
        guard let ctx = makeTopLeftContext(width: initial.width, height: initial.height) else { throw CaptureError.cropFailed }
        drawImageTopLeft(initial, in: CGRect(origin: .zero, size: initial.pixelSize), ctx: ctx)
        let origin = CGPoint(x: cursor.position.x - frame.minX - cursor.hotSpot.x, y: cursor.position.y - frame.minY - cursor.hotSpot.y)
        drawImageTopLeft(cursor.image, in: CGRect(origin: origin, size: cursor.size).scaled(scale), ctx: ctx)
        guard let image = ctx.makeImage() else { throw CaptureError.cropFailed }
        return image
    }

    /// Uma janela inteira, mesmo coberta, com ou sem a sombra.
    static func windowImage(id: CGWindowID, content: SCShareableContent, shadow: Bool, sRGB: Bool) async throws -> (CGImage, CGFloat) {
        guard let window = content.windows.first(where: { $0.windowID == id }) else { throw CaptureError.windowNotFound }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.width = max(1, Int((filter.contentRect.width * scale).rounded()))
        config.height = max(1, Int((filter.contentRect.height * scale).rounded()))
        config.ignoreShadowsSingleWindow = !shadow
        config.shouldBeOpaque = false
        config.showsCursor = false
        config.captureResolution = .best
        if sRGB { config.colorSpaceName = CGColorSpace.sRGB }
        return (try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config), scale)
    }

    /// As janelas visíveis, da frente para trás.
    @MainActor static func onScreenWindows(in content: SCShareableContent, excluding: Set<CGWindowID>) -> [WindowInfo] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        let apps = Dictionary(content.windows.map { ($0.windowID, $0.owningApplication?.bundleIdentifier ?? "") },
                              uniquingKeysWith: { a, _ in a })
        let titled = Set(NSApp.windows.filter { $0.isVisible && $0.styleMask.contains(.titled) }.map { CGWindowID($0.windowNumber) })
        return windowTargets(list, applications: apps, titled: titled, excluding: excluding)
    }

    /// Filtra a lista do sistema: fora o Dock, a barra de menus, janelas minúsculas, invisíveis e as `excluding`.
    static func windowTargets(_ list: [[String: Any]], applications: [CGWindowID: String],
                              titled: Set<CGWindowID> = [], excluding: Set<CGWindowID> = []) -> [WindowInfo] {
        list.compactMap { d in
            guard let layer = d[kCGWindowLayer as String] as? Int,
                  (0...Int(NSWindow.Level.popUpMenu.rawValue)).contains(layer), layer != Int(NSWindow.Level.mainMenu.rawValue),
                  let id = d[kCGWindowNumber as String] as? CGWindowID, !excluding.contains(id),
                  let app = applications[id], app != "com.apple.dock", app != "com.apple.WindowManager",
                  let boundsDict = d[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width > 40, bounds.height > 40,
                  (d[kCGWindowAlpha as String] as? Double ?? 1) > 0.05 else { return nil }
            return WindowInfo(id: id, frame: bounds, ownerName: d[kCGWindowOwnerName as String] as? String ?? "",
                              title: d[kCGWindowName as String] as? String ?? "", isPanel: layer > 0 && !titled.contains(id))
        }
    }
}

/// Fundo da captura de janela.
enum WindowBackdrop {
    static func colors(_ style: WindowBackground) -> [CGColor] {
        switch style {
        case .sunset: [CGColor(red: 0.99, green: 0.55, blue: 0.35, alpha: 1), CGColor(red: 0.85, green: 0.25, blue: 0.55, alpha: 1)]
        case .ocean: [CGColor(red: 0.25, green: 0.75, blue: 0.95, alpha: 1), CGColor(red: 0.2, green: 0.3, blue: 0.85, alpha: 1)]
        case .forest: [CGColor(red: 0.55, green: 0.85, blue: 0.5, alpha: 1), CGColor(red: 0.1, green: 0.5, blue: 0.45, alpha: 1)]
        case .graphite: [CGColor(gray: 0.35, alpha: 1), CGColor(gray: 0.12, alpha: 1)]
        case .transparent, .wallpaper: [CGColor(gray: 0.5, alpha: 1), CGColor(gray: 0.3, alpha: 1)]
        }
    }

    /// O papel de parede da tela, quando é um arquivo de imagem.
    static func wallpaper(for screen: NSScreen) -> CGImage? {
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Pinta `rect` com o fundo: o papel de parede cortando as sobras, ou o degradê.
    static func fill(_ style: WindowBackground, rect: CGRect, wallpaper: CGImage?, in ctx: CGContext) {
        guard style != .transparent else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: rect)
        if style == .wallpaper, let wallpaper {
            let s = max(rect.width / CGFloat(wallpaper.width), rect.height / CGFloat(wallpaper.height))
            let size = CGSize(width: CGFloat(wallpaper.width) * s, height: CGFloat(wallpaper.height) * s)
            drawImageTopLeft(wallpaper, in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                                                   width: size.width, height: size.height), ctx: ctx)
        } else {
            // Sem o arquivo do papel de parede (dinâmico, pasta, cor), usa o azul.
            let c = colors(style == .wallpaper ? .ocean : style)
            guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: c as CFArray,
                                            locations: [0, 1]) else { return }
            ctx.drawLinearGradient(gradient, start: rect.origin, end: CGPoint(x: rect.maxX, y: rect.maxY), options: [])
        }
    }

    /// Põe a janela sobre o fundo escolhido, com `padding` pontos de margem; `nil` quando é transparente.
    static func compose(_ image: CGImage, scale: CGFloat, style: WindowBackground, padding: CGFloat,
                        wallpaper: CGImage? = nil) -> CGImage? {
        guard style != .transparent else { return nil }
        let pad = Int(padding * scale)
        let w = image.width + 2 * pad, h = image.height + 2 * pad
        guard let ctx = makeTopLeftContext(width: w, height: h) else { return nil }
        fill(style, rect: CGRect(x: 0, y: 0, width: w, height: h), wallpaper: wallpaper, in: ctx)
        drawImageTopLeft(image, in: CGRect(x: pad, y: pad, width: image.width, height: image.height), ctx: ctx)
        return ctx.makeImage()
    }
}
