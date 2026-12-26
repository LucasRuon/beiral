import AppKit
import Carbon.HIToolbox
import ImageIO
import Testing
@testable import Beiral

/// Fake image: red left half, blue right half.
private func halves(_ w: Int = 40, _ h: Int = 20) -> CGImage {
    let ctx = makeTopLeftContext(width: w, height: h)!
    ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w / 2, height: h))
    ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: w / 2, y: 0, width: w - w / 2, height: h))
    return ctx.makeImage()!
}

/// Pixel color, counting from the top.
private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    bytes.withUnsafeMutableBytes { raw in
        let ctx = CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    let at = (y * image.width + x) * 4
    return [Int(bytes[at]), Int(bytes[at + 1]), Int(bytes[at + 2])]
}

/// Capture factory defaults, written only to the test suite (`register` would apply process-wide).
private func factoryDefaults() throws -> UserDefaults {
    let d = try #require(UserDefaults(suiteName: testSuiteName()))
    for (key, value) in Preferences.factory where key.hasPrefix("capture") { d.set(value, forKey: key) }
    return d
}

@Suite struct CaptureNameTests {
    @Test func defaultNameIncludesDateTimeAndApp() {
        let date = Date(timeIntervalSince1970: 0)
        let name = CaptureOutput.baseName(pattern: "{app} {data} {hora}", date: date, app: "Meu/App:1")
        #expect(name.hasPrefix("Meu-App.1 19"))
        #expect(!name.contains("{") && !name.contains("/") && !name.contains(":"))
    }

    @Test func emptyOrHiddenNameUsesTheDefault() {
        #expect(CaptureOutput.baseName(pattern: "   ", app: "X").hasPrefix("Capture "))
        #expect(CaptureOutput.baseName(pattern: "...", app: "X").hasPrefix("Capture "))
        #expect(CaptureOutput.sanitized(".escondido") == "escondido")
    }

    @MainActor @Test func threeFormatsSaveWithoutOverwriting() throws {
        let dir = TempDir()
        for format in CaptureFormat.allCases {
            let first = try CaptureOutput.write(halves(), scale: 2, format: format, name: "a", retinaSuffix: true, in: dir.url)
            let second = try CaptureOutput.write(halves(), scale: 2, format: format, name: "a", retinaSuffix: true, in: dir.url)
            #expect(first.lastPathComponent == "a@2x.\(format.fileExtension)")
            #expect(second.lastPathComponent == "a@2x 2.\(format.fileExtension)")
            let read = try #require(CaptureOutput.read(CGImageSourceCreateWithURL(first as CFURL, nil)))
            #expect(read.0.width == 40 && read.1 == 2)
        }
    }

    @Test func capturesAreSequentialAndOutlined() {
        let (small, scale) = CaptureOutput.oneX(halves(), scale: 2)
        #expect(small.width == 20 && small.height == 10 && scale == 1)
        #expect(pixel(small, 2, 2) == [255, 0, 0])
        // 1x stays unchanged.
        #expect(CaptureOutput.oneX(halves(), scale: 1).0.width == 40)
        let framed = CaptureOutput.bordered(halves(), scale: 1)
        #expect(framed.width == 40 && pixel(framed, 0, 0)[0] < 255 && pixel(framed, 5, 5) == [255, 0, 0])
    }

    @Test func pngTiffAndFileAreCopiedOnlyWhenRequested() throws {
        let board = NSPasteboard(name: .init("beiral-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        CaptureOutput.copy(halves(), scale: 2, fileURL: nil, to: board)
        #expect(board.data(forType: .png) != nil && board.data(forType: .tiff) != nil)
        #expect(board.string(forType: .fileURL) == nil)
        CaptureOutput.copy(halves(), scale: 2, fileURL: URL(fileURLWithPath: "/tmp/x.png"), to: board)
        #expect(board.string(forType: .fileURL) == "file:///tmp/x.png")
    }
}

@Suite struct CaptureReviewTests {
    @Test func copyingAloneDoesNotRequireAFile() {
        #expect(!AfterCapture(copy: true).needsFile)
        #expect(AfterCapture(copy: true, tray: true).needsFile)
        #expect(AfterCapture().needsFile)   // with no action requested, the thumbnail appears
    }

    @Test func temporaryCaptureIsNotTreatedAsSaved() {
        let dir = TempDir()
        let inside = dir.write("temp/a.png", "a"), outside = dir.write("salvas/a.png", "a")
        let folder = dir.url.appendingPathComponent("temp")
        #expect(CaptureFolders.isTemporary(inside, in: folder))
        #expect(!CaptureFolders.isTemporary(outside, in: folder))
    }

    @Test func orientedPhotoAppearsUpright() throws {
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, halves(), [kCGImagePropertyOrientation: 6] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        let read = try #require(CaptureOutput.read(CGImageSourceCreateWithData(data, nil)))
        #expect(read.0.width == 20 && read.0.height == 40)
    }

    @MainActor @Test func closedThumbnailIsDetached() async throws {
        let dir = TempDir()
        let quick = QuickAccess()
        quick.show(CaptureItem(image: halves(), fileURL: dir.write("a.png", "a"), scale: 1, isSaved: true))
        weak var card: QuickAccess.Card?
        weak var item: CaptureItem?
        autoreleasepool {
            card = quick.cards.first
            item = card?.item
            if let card { quick.close(card) }
        }
        for _ in 0..<40 where card != nil || item != nil { try await Task.sleep(for: .milliseconds(100)) }
        #expect(card == nil && item == nil)
    }

    @MainActor @Test func countdownCanBeCancelled() async throws {
        #expect(!CaptureCountdown.cancel())
        let counting = Task { await CaptureCountdown.run(seconds: 30) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(CaptureCountdown.cancel())
        #expect(await counting.value == false)
    }
}

@Suite struct CaptureImageTests {
    @Test func frozenScreenIsCroppedInPoints() async throws {
        // A 20×10-point screen captured at 2x.
        let crop = try await ScreenCapture.selectionImage(initial: halves(), frame: CGRect(x: 0, y: 0, width: 20, height: 10),
                                                          freeze: true, rect: CGRect(x: 10, y: 2, width: 5, height: 4), cursor: nil) { _ in
            halves(2, 2)
        }
        #expect(crop.width == 10 && crop.height == 8)
        #expect(pixel(crop, 0, 0) == [0, 0, 255])
    }

    @Test func unfrozenCaptureTakesAnotherPhoto() async throws {
        var asked: CGRect?
        let image = try await ScreenCapture.selectionImage(initial: halves(), frame: .zero, freeze: false,
                                                           rect: CGRect(x: 1, y: 1, width: 3, height: 3), cursor: nil) { rect in
            asked = rect
            return halves(6, 6)
        }
        #expect(image.width == 6 && asked == CGRect(x: 1, y: 1, width: 3, height: 3))
    }

    @Test func pointerIsDrawnOnlyOnItsOwnScreen() async throws {
        let dot = makeTopLeftContext(width: 4, height: 4)!
        dot.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        dot.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let cursor = CaptureCursor(position: CGPoint(x: 102, y: 2), hotSpot: .zero, size: CGSize(width: 2, height: 2), image: dot.makeImage()!)
        func shot(_ frame: CGRect) async throws -> CGImage {
            try await ScreenCapture.selectionImage(initial: halves(), frame: frame, freeze: true, rect: nil, cursor: cursor) { _ in halves() }
        }
        let inside = try await shot(CGRect(x: 100, y: 0, width: 20, height: 10))
        #expect(pixel(inside, 5, 5) == [0, 255, 0])
        let outside = try await shot(CGRect(x: 0, y: 0, width: 20, height: 10))
        #expect(pixel(outside, 5, 5) == [255, 0, 0])
    }

    @Test func windowBackgroundIsApplied() throws {
        #expect(WindowBackdrop.compose(halves(), scale: 2, style: .transparent, padding: 10) == nil)
        let framed = try #require(WindowBackdrop.compose(halves(), scale: 2, style: .graphite, padding: 10))
        #expect(framed.width == 80 && framed.height == 60)
        #expect(pixel(framed, 21, 21) == [255, 0, 0])
        #expect(pixel(framed, 0, 0) != [255, 0, 0])
        // Without the wallpaper file, uses a gradient instead of failing.
        #expect(WindowBackdrop.compose(halves(), scale: 1, style: .wallpaper, padding: 4) != nil)
    }

    @Test func windowListExcludesDockMenuBarTinyAndOwnWindows() {
        func entry(_ id: CGWindowID, layer: Int = 0, width: Double = 300, alpha: Double = 1) -> [String: Any] {
            [kCGWindowNumber as String: id, kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha,
             kCGWindowOwnerName as String: "App", kCGWindowBounds as String:
                CGRect(x: 0, y: 0, width: width, height: 200).dictionaryRepresentation]
        }
        let list = [entry(1), entry(2, layer: Int(NSWindow.Level.mainMenu.rawValue)), entry(3, width: 20), entry(4, alpha: 0),
                    entry(5), entry(6), entry(7, layer: 3), entry(8, layer: -1)]
        var apps: [CGWindowID: String] = [:]
        for id in CGWindowID(1)...8 { apps[id] = "com.exemplo" }
        apps[5] = "com.apple.dock"
        let windows = ScreenCapture.windowTargets(list, applications: apps, excluding: [6])
        #expect(windows.map(\.id) == [1, 7])
        #expect(!windows[0].isPanel && windows[1].isPanel)
        #expect(WindowInfo.frontmost(in: windows, at: CGPoint(x: 5, y: 5))?.id == 1)
    }
}

@Suite struct CaptureFlowTests {
    @Test func permissionIsRequestedOnlyOnce() {
        #expect(CapturePermission.step(granted: true, asked: false) == .proceed)
        #expect(CapturePermission.step(granted: false, asked: false) == .request)
        #expect(CapturePermission.step(granted: false, asked: true) == .explain)
    }

    @Test func captureFollowsTheSettings() throws {
        let d = try factoryDefaults()
        #expect(AfterCapture.fromSettings(d) == AfterCapture(quickAccess: true, copy: false, save: true, tray: true))
        #expect(AfterCapture(copy: true, save: true).summary == "Copied, saved")
        #expect(AfterCapture(tray: true).summary == "In the Shelf")
        #expect(AfterCapture().summary == "Captured")
    }

    @Test func thumbnailsStackFromBottomToTop() {
        let screen = CGRect(x: 100, y: 0, width: 1000, height: 500)
        let size = CGSize(width: 200, height: 200)
        let left = QuickAccess.frames(sizes: [size, size, size], in: screen, left: true)
        #expect(left[0] == CGRect(x: 120, y: 20, width: 200, height: 200))
        #expect(left[1]?.minY == 232 && left[2] == nil)
        #expect(QuickAccess.frames(sizes: [size], in: screen, left: false)[0]?.maxX == 1080)
    }

    @Test func recentItemsExcludeDuplicatesAndMissingFiles() throws {
        let d = try #require(UserDefaults(suiteName: testSuiteName()))
        let dir = TempDir()
        let a = dir.write("a.png", "a"), b = dir.write("b.png", "b"), c = dir.url.appendingPathComponent("c.png")
        CaptureRecents.add(a, d)
        CaptureRecents.add(b, d)
        CaptureRecents.add(a, d)
        CaptureRecents.add(c, d)
        #expect(CaptureRecents.list(d).map(\.lastPathComponent) == ["a.png", "b.png"])
        CaptureRecents.replace(b, with: dir.write("d.png", "d"), d)
        CaptureRecents.remove(a, d)
        #expect(CaptureRecents.list(d).map(\.lastPathComponent) == ["d.png"])
    }

    @Test func oldTemporaryFilesAreRemoved() {
        let dir = TempDir()
        dir.write("velha.png", "x")
        CaptureFolders.cleanTemporary(in: dir.url, days: 3, now: Date())
        #expect(FileManager.default.fileExists(atPath: dir.path("velha.png")))
        CaptureFolders.cleanTemporary(in: dir.url, days: 3, now: Date().addingTimeInterval(5 * 24 * 3600))
        #expect(!FileManager.default.fileExists(atPath: dir.path("velha.png")))
    }

    @Test func captureShortcutsMatchPrintou() throws {
        let area = ShortcutAction.shotArea.standard
        #expect(area.code == kVK_ANSI_4 && area.modifiers == controlKey | shiftKey)
        let all = ShortcutAction.allCases.map(\.standard)
        #expect(Set(all).count == all.count)
        // Pinning and history have no default shortcuts.
        for action in CaptureAction.allCases where ![.clipboardImage, .editor, .recordGIF, .pinArea, .pinImage, .pinClipboard,
                                                     .togglePins, .history].contains(action) {
            #expect(ShortcutAction.capture(action) != nil)
        }
        for action in ShortcutAction.allCases where action.captureAction != nil {
            #expect(action.workspace == nil)
            #expect(action.standard.problem(for: action, others: ShortcutAction.all(.init(suiteName: testSuiteName())!), system: []) == nil)
        }
        let d = try factoryDefaults()
        d.set(true, forKey: Pref.workspaceShortcuts)
        #expect(ShortcutAction.shotArea.isEnabled(d) && ShortcutAction.capture.isEnabled(d))
        d.set(false, forKey: Pref.captureShortcuts)
        d.set(false, forKey: Pref.captureArea)
        #expect(!ShortcutAction.shotArea.isEnabled(d) && !ShortcutAction.capture.isEnabled(d))
    }

    @Test func finderOpensImagesInBeiral() throws {
        let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Info.plist")
        let info = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any])
        let types = try #require(info["CFBundleDocumentTypes"] as? [[String: Any]])
        let images = types.first { $0["LSItemContentTypes"] as? [String] == ["public.image"] }
        #expect(images?["LSHandlerRank"] as? String == "Alternate")
        // Opens the compatible project format without taking over its default app association.
        let printou = types.first { $0["LSItemContentTypes"] as? [String] == ["app.printou.project"] }
        #expect(printou?["LSHandlerRank"] as? String == "Alternate")
    }
}
