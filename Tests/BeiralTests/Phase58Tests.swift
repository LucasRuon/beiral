import AppKit
import CoreImage.CIFilterBuiltins
import Testing
@testable import Beiral

/// A mock page: nonrepeating gray blocks generated with a fixed random seed.
private func page(_ width: Int, _ height: Int) -> CGImage {
    let ctx = makeTopLeftContext(width: width, height: height)!
    var seed: UInt64 = 58
    func next(_ n: Int) -> Int {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((seed >> 33) % UInt64(n))
    }
    for y in stride(from: 0, to: height, by: 6) {
        for x in stride(from: 0, to: width, by: 10) {
            ctx.setFillColor(CGColor(gray: CGFloat(next(256)) / 255, alpha: 1))
            ctx.fill(CGRect(x: x, y: y, width: 10, height: 6))
        }
    }
    return ctx.makeImage()!
}

private func bytes(_ image: CGImage) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
    out.withUnsafeMutableBytes { raw in
        let ctx = CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return out
}

/// Mean difference per channel; 255 if the sizes do not match.
private func difference(_ a: CGImage, _ b: CGImage) -> Double {
    guard a.width == b.width, a.height == b.height else { return 255 }
    let x = bytes(a), y = bytes(b)
    return Double(zip(x, y).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(x.count)
}

/// The frame the screen would show after scrolling `y` pixels.
private func frame(_ page: CGImage, y: Int = 0, x: Int = 0, width: Int = 320, height: Int = 240) -> CGImage {
    page.cropping(to: CGRect(x: x, y: y, width: width, height: height))!
}

@Suite struct ScrollStitcherTests {
    @Test func verticalScrollingIsStitched() throws {
        let page = page(320, 900)
        var stitcher = DirectionalStitcher()
        #expect(stitcher.add(frame(page)) == .first)
        for y in [70, 150, 260, 300, 430] {
            guard case .appended = stitcher.add(frame(page, y: y)) else { Issue.record("não emendou em \(y)"); return }
        }
        #expect(stitcher.direction == .vertical)
        #expect(stitcher.totalLength == 670 && stitcher.frameCount == 6)
        let result = try #require(stitcher.render())
        #expect(difference(result, frame(page, height: 670)) < 1)
    }

    @Test func horizontalScrollingIsStitched() throws {
        let page = page(900, 240)
        var stitcher = DirectionalStitcher()
        _ = stitcher.add(frame(page, width: 300))
        for x in [90, 170, 300] {
            guard case .appended = stitcher.add(frame(page, x: x, width: 300)) else { Issue.record("não emendou em \(x)"); return }
        }
        #expect(stitcher.direction == .horizontal && stitcher.totalLength == 600)
        let result = try #require(stitcher.render())
        #expect(difference(result, frame(page, width: 600)) < 1)
        let preview = try #require(stitcher.preview(fitting: CGSize(width: 200, height: 200)))
        #expect(preview.width == 200 && preview.height == 80)
    }

    @Test func fixedHeaderIsIncludedOnlyOnce() throws {
        let page = page(320, 900), header = self.header()
        func shot(_ y: Int) -> CGImage {
            let ctx = makeTopLeftContext(width: 320, height: 240)!
            drawImageTopLeft(frame(page, y: y), in: CGRect(x: 0, y: 0, width: 320, height: 240), ctx: ctx)
            drawImageTopLeft(header, in: CGRect(x: 0, y: 0, width: 320, height: 40), ctx: ctx)
            return ctx.makeImage()!
        }
        var stitcher = ScrollStitcher()
        _ = stitcher.add(shot(0))
        #expect(stitcher.add(shot(60)) == .appended(60))
        #expect(stitcher.add(shot(120)) == .appended(60))
        let result = try #require(stitcher.render())
        #expect(result.height == 360)
        #expect(difference(result.cropping(to: CGRect(x: 0, y: 40, width: 320, height: 320))!, frame(page, y: 40, height: 320)) < 1)
    }

    private func header() -> CGImage {
        let ctx = makeTopLeftContext(width: 320, height: 40)!
        ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 40))
        return ctx.makeImage()!
    }

    @Test func missingStopAndMaximumSizeAreHandled() {
        let page = page(320, 1200)
        var stitcher = ScrollStitcher()
        stitcher.maxHeight = 300
        _ = stitcher.add(frame(page))
        #expect(stitcher.add(frame(page)) == .unchanged)
        // Skipped an entire screen: nothing to match.
        #expect(stitcher.add(frame(page, y: 700)) == .lost)
        #expect(stitcher.add(frame(page, width: 300)) == .lost)
        #expect(stitcher.add(frame(page, y: 50)) == .appended(50))
        #expect(stitcher.add(frame(page, y: 120)) == .full)
        #expect(stitcher.totalHeight == 290)
        // The pixel limit also applies to wide areas.
        var wide = ScrollStitcher()
        wide.maxPixels = 320 * 250
        _ = wide.add(frame(page))
        #expect(wide.add(frame(page, y: 40)) == .full)
    }

    @Test func onlyNewTracksAreSaved() {
        let page = page(320, 900)
        var stitcher = ScrollStitcher()
        for y in [0, 30, 60] { _ = stitcher.add(frame(page, y: y)) }
        #expect(stitcher.slices.map(\.height) == [240, 30, 30])
        #expect(stitcher.slices.map { $0.bytesPerRow * $0.height }.last! < 320 * 40 * 4)
    }

    @Test func flatAreaDoesNotCreateScrolling() {
        let ctx = makeTopLeftContext(width: 320, height: 240)!
        ctx.setFillColor(CGColor(gray: 0.5, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        var stitcher = ScrollStitcher()
        _ = stitcher.add(ctx.makeImage()!)
        #expect(stitcher.add(ctx.makeImage()!) == .blank)
    }

    @MainActor @Test func automaticScrollingKnowsWhenToStop() {
        typealias Gate = ScrollingCaptureSession.AutoScrollGate
        var end = Gate()
        #expect([.unchanged, .unchanged, .unchanged].map { end.next($0, undecided: false) } == [.go, .go, .finish])
        var lost = Gate()
        #expect([.lost, .lost, .appended(1), .lost, .lost, .lost].map { lost.next($0, undecided: false) }
                == [.go, .go, .go, .go, .go, .stopLost])
        // Nothing has moved downward since the start: try sideways before finishing.
        var sideways = Gate()
        #expect((0..<6).map { _ in sideways.next(.unchanged, undecided: true) } == [.go, .go, .sideways, .go, .go, .finish])
        var blank = Gate()
        #expect((0..<10).map { _ in blank.next(.blank, undecided: false) }.firstIndex(of: .finish) == 9)
    }

    @MainActor @Test func testPageIsStitched() {
        let size = CGSize(width: 300, height: 240)
        var stitcher = DirectionalStitcher()
        _ = stitcher.add(CaptureSource.page(size, offset: 0))
        #expect(stitcher.add(CaptureSource.page(size, offset: 80)) == .appended(160))
    }
}

@Suite struct CaptureTextTests {
    @Test func linesFollowReadingOrder() {
        let items: [(CGRect, String)] = [
            (CGRect(x: 0.5, y: 0.81, width: 0.2, height: 0.05), "mundo"),
            (CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.05), "segunda"),
            (CGRect(x: 0.1, y: 0.80, width: 0.2, height: 0.05), "Olá"),
        ]
        #expect(TextRecognizer.joinLines(items) == "Olá mundo\nsegunda")
    }

    @Test func outputIncludesLinkAndNotice() {
        let result = TextRecognizer.Result(text: "linha um\nlinha dois", codes: ["https://exemplo.com/a"])
        #expect(TextRecognizer.output(result, keepLineBreaks: true) == "https://exemplo.com/a\n\nlinha um\nlinha dois")
        #expect(TextRecognizer.output(result, keepLineBreaks: false) == "https://exemplo.com/a linha um linha dois")
        #expect(TextRecognizer.link(in: "veja https://exemplo.com/a agora")?.host() == "exemplo.com")
        // A QR code does not open other URL schemes.
        #expect(TextRecognizer.link(in: "file:///etc/hosts e mailto:a\u{40}b.com") == nil)
        #expect(TextRecognizer.notice(for: "https://exemplo.com/a", isCode: true, sensitive: false) == "QR code copied · link: exemplo.com")
        #expect(TextRecognizer.notice(for: "a\nb", isCode: false, sensitive: false) == "Text copied: a b")
        let secret = "senha: abc12345"
        let notice = TextRecognizer.notice(for: secret, isCode: false, sensitive: true)
        #expect(!notice.contains("abc") && notice == "Text copied (15 characters)")
    }

    @Test func secretIsHiddenAndExcludedFromHistory() {
        #expect(TextRecognizer.isSecretCode("otpauth://totp/x?secret=ABC"))
        #expect(TextRecognizer.isSecretCode("WIFI:T:WPA;S:casa;P:minhasenha;;"))
        #expect(!TextRecognizer.isSecretCode("WIFI:T:nopass;S:aberta;P:;;"))
        #expect(!TextRecognizer.isSecretCode("https://exemplo.com"))
        let form = TextRecognizer.Result(text: "Nome: Ana\nCPF: 529.982.247-25", codes: [])
        #expect(TextRecognizer.isSensitive(form, categories: .all))
        #expect(!TextRecognizer.isSensitive(TextRecognizer.Result(text: "bom dia", codes: []), categories: .all))
        let board = NSPasteboard(name: .init("beiral-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        TextRecognizer.write("segredo", hidden: true, to: board)
        #expect(board.string(forType: .string) == "segredo" && ClipPasteboard.isHidden(board))
        TextRecognizer.write("normal", hidden: false, to: board)
        #expect(!ClipPasteboard.isHidden(board))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil, "The CI virtual machine cannot read images with Vision"))
    func textAndQRCodeAreReadFromATestImage() async throws {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data("https://exemplo.com/fase58".utf8)
        let code = try #require(filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)))
        let qr = try #require(CIContext().createCGImage(code, from: code.extent))
        let ctx = try #require(CGContext(data: nil, width: 900, height: 500, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 500))
        ctx.draw(qr, in: CGRect(x: 40, y: 40, width: qr.width, height: qr.height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSAttributedString(string: "Entalhe no Beiral", attributes: [
            .font: NSFont.systemFont(ofSize: 56), .foregroundColor: NSColor.black,
        ]).draw(at: CGPoint(x: 40, y: 380))
        NSGraphicsContext.restoreGraphicsState()
        let result = try await TextRecognizer.recognize(try #require(ctx.makeImage()), language: .auto)
        #expect(result.codes == ["https://exemplo.com/fase58"])
        #expect(result.text.contains("Entalhe no Beiral"))
    }
}

@Suite struct CaptureExtrasTests {
    @Test func newShortcutsMatchPrintou() throws {
        #expect(ShortcutAction.shotText.standard.code == 0x1A && ShortcutAction.shotScroll.standard.code == 0x1C) // ⌃⇧7 and ⌃⇧8
        #expect(ShortcutAction.capture(.text) == .shotText && ShortcutAction.capture(.scroll) == .shotScroll)
        #expect(ShortcutAction.capture(.desktopIcons) == .shotDesktopIcons)
        // Append at the end: the position is the shortcut identifier in the system.
        #expect(Array(ShortcutAction.allCases.suffix(5)) == [.shotScroll, .shotText, .shotDesktopIcons, .shotHistory, .shotPin])
        #expect(!CaptureAction.desktopIcons.needsPermission && CaptureAction.text.needsPermission)
    }

    @MainActor @Test func iconsAppearOnlyWhenConfigured() async throws {
        let d = try #require(UserDefaults(suiteName: testSuiteName()))
        #expect(await DesktopIcons.shared.hideForCapture(d) == false)
        #expect(DesktopIcons.shared.windows.isEmpty && !DesktopIcons.shared.isHidden)
    }
}
