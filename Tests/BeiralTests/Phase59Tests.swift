import AppKit
import Testing
@testable import Beiral

/// A solid image, or black and white vertical stripes (an easy-to-measure "secret").
private func image(_ width: Int, _ height: Int, gray: CGFloat = 1, stripes: Bool = false) -> CGImage {
    let ctx = makeTopLeftContext(width: width, height: height)!
    ctx.setFillColor(CGColor(gray: gray, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    if stripes {
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        for x in stride(from: 0, to: width, by: 4) { ctx.fill(CGRect(x: x, y: 0, width: 2, height: height)) }
    }
    return ctx.makeImage()!
}

/// Pixel color at (x, y), measured from the top left.
private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
    var out = [UInt8](repeating: 0, count: 4)
    out.withUnsafeMutableBytes { raw in
        let ctx = CGContext(data: raw.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
    }
    return out.map(Int.init)
}

private let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)

private func box(_ kind: AnnotationTool, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Annotation {
    Annotation(kind: kind, color: red, width: 4, start: CGPoint(x: x, y: y), end: CGPoint(x: x + w, y: y + h))
}

@Suite @MainActor struct EditorDocumentTests {
    @Test func undoAndRedoWork() {
        let doc = EditorDocument(image: image(100, 80), pixelScale: 1)
        #expect(!doc.isDirty && !doc.canUndo)
        doc.add(box(.rectangle, 10, 10, 30, 20))
        #expect(doc.isDirty && doc.canUndo)
        doc.undo()
        #expect(doc.annotations.isEmpty && !doc.isDirty && doc.canRedo)
        doc.redo()
        #expect(doc.annotations.count == 1)
    }

    @Test func changingStyleAfterUndoCreatesANewStep() {
        let doc = EditorDocument(image: image(100, 80), pixelScale: 1)
        let shape = box(.rectangle, 10, 10, 30, 20)
        doc.add(shape)
        doc.selectedID = shape.id
        doc.color = CGColor(gray: 0, alpha: 1)
        doc.undo()
        doc.color = CGColor(gray: 0.5, alpha: 1)
        #expect(!doc.canRedo)
        doc.undo()
        #expect(doc.annotations.count == 1 && doc.annotations[0].color == red)
    }

    @Test func thicknessDoesNotChangeColor() {
        let doc = EditorDocument(image: image(100, 80), pixelScale: 1)
        let shape = box(.rectangle, 10, 10, 30, 20)
        doc.add(shape)
        doc.color = CGColor(gray: 0, alpha: 1)
        doc.selectedID = shape.id
        doc.lineWidth = 9
        #expect(doc.annotations[0].color == red && doc.annotations[0].width == 9)
    }

    @Test func resizingTracksTheAddedImage() throws {
        let doc = EditorDocument(image: image(100, 80), pixelScale: 1)
        #expect(doc.resizeOutput(to: CGSize(width: 50, height: 40)))
        #expect(doc.insertImage(image(100, 80), scale: 1))
        let natural = doc.naturalSize
        let out = try #require(doc.render())
        #expect(out.pixelSize == CGSize(width: (natural.width / 2).rounded(), height: (natural.height / 2).rounded()))
    }

    @Test func canvasGrowsWithinTheAction() {
        let doc = EditorDocument(image: image(100, 80), pixelScale: 1)
        doc.add(box(.rectangle, 80, 10, 40, 20))
        doc.expandIfNeeded(enabled: true)
        #expect(doc.fullRect.width >= 136)
        doc.undo()
        #expect(doc.fullRect.width == 100 && doc.annotations.isEmpty)
    }

    @Test func counterContinuesFromTheHighestNumber() {
        let doc = EditorDocument(image: image(100, 80), pixelScale: 1)
        doc.counterStart = 5
        #expect(doc.nextCounter == 5)
        var mark = box(.counter, 10, 10, 0, 0)
        mark.number = 9
        doc.add(mark)
        #expect(doc.nextCounter == 10)
        doc.selectedID = mark.id
        doc.duplicateSelected()
        #expect(doc.annotations.last?.number == 10)
    }

    @Test func croppingBackgroundAndOutputSizeAreApplied() throws {
        let doc = EditorDocument(image: image(200, 100), pixelScale: 2)
        doc.cropRect = CGRect(x: 10, y: 10, width: 100, height: 50)
        #expect(try #require(doc.render()).pixelSize == CGSize(width: 100, height: 50))
        doc.background = EditorBackground(style: .graphite, padding: 10)
        #expect(doc.naturalSize == CGSize(width: 140, height: 90))
        #expect(try #require(doc.render()).pixelSize == CGSize(width: 140, height: 90))
        #expect(doc.resizeOutput(to: CGSize(width: 70, height: 45)))
        #expect(try #require(doc.render()).pixelSize == CGSize(width: 70, height: 45))
        #expect(!doc.resizeOutput(to: CGSize(width: 90_000, height: 10)))
        #expect(doc.resizeOutput(to: doc.naturalSize))
        #expect(doc.outputSize == nil)
        // Cropping preserves the image.
        doc.resetCrop()
        #expect(doc.cropRect == doc.fullRect)
    }

    @Test func joiningImagesEnlargesTheCanvas() throws {
        let doc = EditorDocument(image: image(100, 50, gray: 0), pixelScale: 2)
        #expect(doc.insertImage(image(40, 60), scale: 1)) // 1x on a 2x screen: doubles
        #expect(doc.fullRect.size == CGSize(width: 100 + 48 + 80 + 48, height: 120))
        #expect(doc.annotations.last?.rect == CGRect(x: 148, y: 0, width: 80, height: 120))
        let out = try #require(doc.render())
        #expect(pixel(out, 10, 10) == [0, 0, 0, 255])
        #expect(pixel(out, 180, 60) == [255, 255, 255, 255])
        #expect(pixel(out, 120, 10)[3] == 0) // the gap is transparent
        doc.undo()
        #expect(doc.fullRect.size == CGSize(width: 100, height: 50) && doc.annotations.isEmpty)
    }

    @Test func gapsBetweenImagesShowTheBackground() throws {
        let doc = EditorDocument(image: image(100, 100, gray: 1), pixelScale: 1)
        #expect(doc.insertImage(image(100, 100, gray: 1), scale: 1))
        doc.background = EditorBackground(style: .ocean, padding: 40)
        let out = try #require(doc.render())
        let gap = pixel(out, 40 + 112, 40 + 50)
        #expect(gap[2] > 120 && gap[3] == 255) // blue from the gradient, not the black shadow
        #expect(pixel(out, 40 + 50, 40 + 50) == [255, 255, 255, 255])
    }

    @Test func oversizedImageIsRejected() {
        let doc = EditorDocument(image: image(100, 50), pixelScale: 1)
        #expect(!doc.insertImage(image(40_000, 1), scale: 1))
        #expect(doc.annotations.isEmpty && !doc.canUndo)
    }

    @Test(arguments: [AnnotationTool.pixelate, .blur]) func hidingAppliesToTheAddedImage(kind: AnnotationTool) throws {
        let doc = EditorDocument(image: image(100, 100), pixelScale: 1)
        #expect(doc.insertImage(image(96, 96, stripes: true), scale: 1))
        let rect = try #require(doc.annotations.last?.rect)
        let before = try #require(doc.render())
        let y = Int(rect.midY)
        #expect(abs(pixel(before, Int(rect.minX), y)[0] - pixel(before, Int(rect.minX) + 2, y)[0]) == 255)
        doc.add(box(kind, rect.minX, rect.minY, rect.width, rect.height))
        let after = try #require(doc.render())
        // Adjacent stripes become nearly the same color, including at the image edge.
        for x in [Int(rect.minX), Int(rect.midX)] {
            #expect(abs(pixel(after, x, y)[0] - pixel(after, x + 2, y)[0]) < 40)
        }
    }

    @Test func spotlightDimsOnlyTheOutside() throws {
        let doc = EditorDocument(image: image(100, 100), pixelScale: 1)
        doc.add(box(.spotlight, 20, 20, 30, 30))
        doc.add(box(.spotlight, 30, 30, 30, 30))
        let out = try #require(doc.render())
        #expect(pixel(out, 5, 5)[0] < 130)
        #expect(pixel(out, 25, 25)[0] == 255)
        #expect(pixel(out, 40, 40)[0] == 255) // the intersection of the two stays light
    }
}

@Suite @MainActor struct EditorProjectTests {
    @Test func reopenedSavedProjectRemainsEditable() throws {
        let dir = TempDir()
        let doc = EditorDocument(image: image(200, 100), pixelScale: 2)
        doc.add(box(.arrow, 10, 10, 80, 40))
        var text = box(.text, 20, 20, 0, 0)
        text.text = "olá"
        text.fontSize = 28
        doc.add(text)
        var pen = box(.pen, 0, 0, 0, 0)
        pen.points = [CGPoint(x: 1, y: 2), CGPoint(x: 30, y: 40)]
        doc.add(pen)
        #expect(doc.insertImage(image(30, 30, gray: 0), scale: 2))
        doc.cropRect = CGRect(x: 0, y: 0, width: 150, height: 90)
        doc.background = EditorBackground(style: .forest, padding: 20, cornerRadius: 6, shadow: false)
        doc.outputSize = CGSize(width: 95, height: 65)
        doc.counterStart = 3

        let url = dir.url.appendingPathComponent("a.meunotch")
        try #require(EditorProject(doc: doc)).write(to: url)
        let back = try EditorProject.read(from: url).makeDocument()

        #expect(!back.isDirty && !back.canUndo)
        #expect(back.annotations.map(\.kind) == [.arrow, .text, .pen, .image])
        for (a, b) in zip(back.annotations, doc.annotations) {
            #expect(a.start == b.start && a.end == b.end && a.points == b.points && a.text == b.text && a.width == b.width)
            #expect(EditorProject.components(a.color).hex == (a.kind == .image ? "#000000" : "#FF0000"))
        }
        #expect(back.annotations.last?.image?.pixelSize == CGSize(width: 30, height: 30))
        #expect(back.cropRect == doc.cropRect && back.background == doc.background)
        #expect(back.outputSize == doc.outputSize && back.counterStart == 3 && back.pixelScale == 2)
        // Still editable: the object can be moved and deleted.
        back.selectedID = back.annotations[1].id
        back.annotations[1].offset(by: CGPoint(x: 5, y: 5))
        back.deleteSelected()
        #expect(back.annotations.count == 3 && back.isDirty)
    }

    @Test func printouProjectOpensAndSavesInTheSameFormat() throws {
        let dir = TempDir()
        let png = try #require(CaptureOutput.encode(image(40, 30), format: .png, scale: 1)).base64EncodedString()
        let url = dir.write("velho.printou", """
        {"version":1,"image":"\(png)","pixelScale":1,"crop":[[0,0],[40,30]],"counterStart":1,
         "background":{"name":"","style":"desktop","padding":16,"cornerRadius":8,"shadow":true},
         "items":[{"kind":"filledRectangle","color":"#00FF00","alpha":1,"width":4,"start":[2,2],"end":[10,10],
                   "points":[],"text":"","fontSize":0,"number":0}]}
        """)
        #expect(EditorProject.isProject(url))
        let doc = try EditorProject.read(from: url).makeDocument()
        #expect(doc.annotations.first?.kind == .filledRectangle && doc.background?.style == .wallpaper)
        #expect(EditorProject(doc: doc)?.background?.style == "desktop")
    }

    @Test func damagedOrUnknownProjectIsRejected() throws {
        let dir = TempDir()
        let garbage = dir.write("x.meunotch", "isto não é um projeto")
        #expect(throws: ProjectError.self) { try EditorProject.read(from: garbage) }
        let doc = EditorDocument(image: image(10, 10), pixelScale: 1)
        doc.add(box(.rectangle, 1, 1, 5, 5))
        var project = try #require(EditorProject(doc: doc))
        project.items[0].kind = "objetoDoFuturo"
        #expect(throws: ProjectError.self) { try project.makeDocument() }
        project.items[0].kind = "rectangle"
        project.version = 2
        #expect(throws: ProjectError.self) { try project.makeDocument() }
    }
}

@Suite struct EditorSaveTests {
    private let folder = URL(fileURLWithPath: "/nao-existe/Capturas")

    @Test func savedCaptureIsReplacedInPlace() {
        let url = URL(fileURLWithPath: "/nao-existe/Capturas/a.jpg")
        let target = EditorSave.destination(for: url, isSaved: true, isExternal: false, folder: folder, preferred: .png)
        #expect(target.url == url && target.format == .jpeg && target.replaces)
    }

    @Test func userFileIsNeverOverwritten() {
        let url = URL(fileURLWithPath: "/nao-existe/Fotos/ferias.jpg")
        let target = EditorSave.destination(for: url, isSaved: true, isExternal: true, folder: folder, preferred: .png)
        #expect(target.url == folder.appendingPathComponent("ferias (edited).png") && !target.replaces)
    }

    @Test func temporaryFileMovesToTheFolderWithItsName() {
        let url = URL(fileURLWithPath: "/nao-existe/tmp/Captura.png")
        let target = EditorSave.destination(for: url, isSaved: false, isExternal: false, folder: folder, preferred: .heic)
        #expect(target.url == folder.appendingPathComponent("Captura.png") && !target.replaces)
    }

    @Test func openingInTheEditorAfterCaptureRequiresAFile() {
        #expect(AfterCapture(copy: true, annotate: true).needsFile)
        #expect(!AfterCapture(copy: true).needsFile)
    }

    @Test @MainActor func clipboardImagesAreRead() throws {
        let board = NSPasteboard(name: NSPasteboard.Name("beiral-teste-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        #expect(!EditorImages.hasImage(board) && EditorImages.read(board).isEmpty)
        board.clearContents()
        board.setData(try #require(CaptureOutput.encode(image(8, 6), format: .png, scale: 2)), forType: .png)
        #expect(EditorImages.hasImage(board))
        let read = try #require(EditorImages.read(board).first)
        #expect(read.0.pixelSize == CGSize(width: 8, height: 6) && read.1 == 2)
    }
}
