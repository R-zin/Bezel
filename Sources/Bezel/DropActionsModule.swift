import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import Vision

/// Quick actions offered for the files on the shelf.
enum DropAction: String, CaseIterable, Identifiable {
    case extractText
    case zipAndShare
    case convertToPDF

    var id: String { rawValue }

    var title: String {
        switch self {
        case .extractText: return "Text"
        case .zipAndShare: return "Zip"
        case .convertToPDF: return "PDF"
        }
    }

    var symbol: String {
        switch self {
        case .extractText: return "text.viewfinder"
        case .zipAndShare: return "doc.zipper"
        case .convertToPDF: return "doc.richtext"
        }
    }

    var help: String {
        switch self {
        case .extractText: return "Extract text from images (OCR) and copy it"
        case .zipAndShare: return "Compress everything into one .zip"
        case .convertToPDF: return "Combine images and text files into a PDF"
        }
    }
}

enum DropActionError: LocalizedError {
    case nothingToProcess
    case zipFailed(Int32)
    case pdfFailed

    var errorDescription: String? {
        switch self {
        case .nothingToProcess: return "Nothing on the shelf fits this action"
        case .zipFailed(let status): return "zip failed (exit \(status))"
        case .pdfFailed: return "Couldn't create the PDF"
        }
    }
}

@MainActor
final class DropActionRunner: ObservableObject {
    @Published private(set) var running: DropAction?

    /// Generated files live here: the system temporary directory, cleaned by macOS.
    nonisolated static var outputDirectory: URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Bezel", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    // MARK: Availability

    func availableActions(for urls: [URL]) -> [DropAction] {
        guard !urls.isEmpty else { return [] }
        var actions: [DropAction] = []
        if urls.contains(where: Self.isImage) {
            actions.append(.extractText)
        }
        if urls.count > 1 || urls.contains(where: Self.isDirectory) {
            actions.append(.zipAndShare)
        }
        if urls.contains(where: { Self.isImage($0) || Self.isConvertibleText($0) }) {
            actions.append(.convertToPDF)
        }
        return actions
    }

    nonisolated static func isImage(_ url: URL) -> Bool {
        contentType(of: url)?.conforms(to: .image) ?? false
    }

    nonisolated static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
    }

    nonisolated static func isConvertibleText(_ url: URL) -> Bool {
        guard let type = contentType(of: url), !type.conforms(to: .pdf) else { return false }
        return type.conforms(to: .plainText) || type.conforms(to: .rtf) || type.conforms(to: .rtfd)
            || type.conforms(to: .html) || type.conforms(to: .sourceCode)
    }

    nonisolated private static func contentType(of url: URL) -> UTType? {
        (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
    }

    // MARK: Running

    /// Runs `action` on the shelf's files. `toast` reports the outcome to the user.
    func run(_ action: DropAction, shelf: ShelfStore, toast: @escaping (String) -> Void) {
        guard running == nil else { return }
        let urls = shelf.urls
        running = action

        Task { [weak self] in
            defer { self?.running = nil }
            do {
                switch action {
                case .extractText:
                    let text = try await Self.recognizeText(in: urls.filter(Self.isImage))
                    if text.isEmpty {
                        toast("No text found")
                    } else {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        toast("Copied \(text.count) characters of text")
                    }
                case .zipAndShare:
                    let archive = try await Self.zip(urls)
                    withAnimation(NotchViewModel.spring) { shelf.replaceAll(with: [archive]) }
                    toast("Zipped \(urls.count) item\(urls.count == 1 ? "" : "s") · ready to share")
                case .convertToPDF:
                    let pdf = try await Self.makePDF(from: urls)
                    withAnimation(NotchViewModel.spring) { shelf.add([pdf.url]) }
                    toast("Created PDF · \(pdf.pages) page\(pdf.pages == 1 ? "" : "s")")
                }
            } catch {
                toast(error.localizedDescription)
            }
        }
    }

    // MARK: OCR (Vision)

    static func recognizeText(in images: [URL]) async throws -> String {
        guard !images.isEmpty else { throw DropActionError.nothingToProcess }
        return try await Task.detached(priority: .userInitiated) {
            var blocks: [String] = []
            for url in images {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                try VNImageRequestHandler(url: url).perform([request])
                let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                if !lines.isEmpty {
                    blocks.append(lines.joined(separator: "\n"))
                }
            }
            return blocks.joined(separator: "\n\n")
        }.value
    }

    // MARK: Zip

    static func zip(_ urls: [URL]) async throws -> URL {
        guard !urls.isEmpty else { throw DropActionError.nothingToProcess }
        let output = outputDirectory.appendingPathComponent("Bezel-\(timestamp()).zip")

        return try await Task.detached(priority: .userInitiated) {
            let fileManager = FileManager.default
            // Stage symlinks so files from different folders land at the archive root
            // (zip follows symlinks by default, storing the real contents).
            let staging = fileManager.temporaryDirectory
                .appendingPathComponent("Bezel-zip-\(UUID().uuidString)", isDirectory: true)
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? fileManager.removeItem(at: staging) }

            var names: [String] = []
            var used = Set<String>()
            for url in urls {
                var name = url.lastPathComponent
                var counter = 2
                while used.contains(name) {
                    let base = url.deletingPathExtension().lastPathComponent
                    let ext = url.pathExtension
                    name = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
                    counter += 1
                }
                used.insert(name)
                try fileManager.createSymbolicLink(at: staging.appendingPathComponent(name), withDestinationURL: url)
                names.append(name)
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            process.arguments = ["-r", "-q", "-X", output.path] + names
            process.currentDirectoryURL = staging
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw DropActionError.zipFailed(process.terminationStatus)
            }
            return output
        }.value
    }

    // MARK: PDF (PDFKit)

    /// Combines images (one page each) and text/RTF/HTML files (paginated) into one PDF.
    /// Runs off the main actor so large files don't freeze the island.
    nonisolated static func makePDF(from urls: [URL]) async throws -> (url: URL, pages: Int) {
        // HTML import goes through WebKit, which is only safe on the main thread.
        let preloaded = await loadHTML(in: urls)
        return try await Task.detached(priority: .userInitiated) {
            try writePDF(from: urls, html: preloaded.texts)
        }.value
    }

    /// Built on the main actor, then only read by the single background task that draws it.
    private struct PreloadedText: @unchecked Sendable {
        let texts: [URL: NSAttributedString]
    }

    private static func loadHTML(in urls: [URL]) -> PreloadedText {
        var texts: [URL: NSAttributedString] = [:]
        for url in urls where contentType(of: url)?.conforms(to: .html) == true {
            texts[url] = attributedText(at: url)
        }
        return PreloadedText(texts: texts)
    }

    private nonisolated static func attributedText(at url: URL) -> NSAttributedString? {
        try? NSAttributedString(url: url, options: [:], documentAttributes: nil)
    }

    private nonisolated static func writePDF(
        from urls: [URL], html: [URL: NSAttributedString]
    ) throws -> (url: URL, pages: Int) {
        let document = PDFDocument()
        for url in urls {
            if isImage(url) {
                if let image = NSImage(contentsOf: url), let page = PDFPage(image: image) {
                    document.insert(page, at: document.pageCount)
                }
            } else if isConvertibleText(url) {
                let isHTML = contentType(of: url)?.conforms(to: .html) == true
                guard let text = isHTML ? html[url] : attributedText(at: url),
                      let pages = textPDF(from: text)
                else { continue }
                for index in 0..<pages.pageCount {
                    if let page = pages.page(at: index) {
                        document.insert(page, at: document.pageCount)
                    }
                }
            }
        }
        guard document.pageCount > 0 else { throw DropActionError.nothingToProcess }

        let name = urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent : "Bezel-\(timestamp())"
        let output = outputDirectory.appendingPathComponent(name + ".pdf")
        guard document.write(to: output) else { throw DropActionError.pdfFailed }
        return (output, document.pageCount)
    }

    /// US Letter with 0.75" margins.
    nonisolated private static let pageSize = CGSize(width: 612, height: 792)
    nonisolated private static let pageMargin: CGFloat = 54
    nonisolated private static let maximumTextPages = 500

    /// Paginates a text/RTF/HTML file: TextKit flows the text through page-sized containers
    /// and each container is drawn onto its own PDF page.
    private nonisolated static func textPDF(from text: NSAttributedString) -> PDFDocument? {
        guard text.length > 0 else { return nil }

        let storage = NSTextStorage(attributedString: text)
        storage.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value == nil {
                storage.addAttribute(.foregroundColor, value: NSColor.black, range: range)
            }
        }
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)

        let contentSize = CGSize(width: pageSize.width - 2 * pageMargin, height: pageSize.height - 2 * pageMargin)
        var pages: [NSRange] = []
        repeat {
            let container = NSTextContainer(size: contentSize)
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            let range = layout.glyphRange(for: container)
            if range.length == 0 { break }
            pages.append(range)
        } while NSMaxRange(pages[pages.count - 1]) < layout.numberOfGlyphs && pages.count < maximumTextPages
        guard !pages.isEmpty else { return nil }

        let data = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
        else { return nil }

        let previous = NSGraphicsContext.current
        defer { NSGraphicsContext.current = previous }
        for range in pages {
            context.beginPDFPage(nil)
            context.saveGState()
            // TextKit draws in flipped (top-left origin) coordinates.
            context.translateBy(x: 0, y: pageSize.height)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            let origin = CGPoint(x: pageMargin, y: pageMargin)
            layout.drawBackground(forGlyphRange: range, at: origin)
            layout.drawGlyphs(forGlyphRange: range, at: origin)
            context.restoreGState()
            context.endPDFPage()
        }
        context.closePDF()
        return PDFDocument(data: data as Data)
    }

    nonisolated private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}

// MARK: - Views

struct DropActionPills: View {
    @ObservedObject var runner: DropActionRunner
    let urls: [URL]
    let onRun: (DropAction) -> Void

    var body: some View {
        HStack(spacing: 5) {
            ForEach(runner.availableActions(for: urls)) { action in
                Button {
                    onRun(action)
                } label: {
                    HStack(spacing: 4) {
                        if runner.running == action {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.7)
                                .frame(width: 10, height: 10)
                        } else {
                            Image(systemName: action.symbol)
                                .font(.system(size: 9, weight: .bold))
                        }
                        Text(action.title)
                    }
                }
                .buttonStyle(ChipButtonStyle(tint: .white))
                .disabled(runner.running != nil)
                .help(action.help)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(NotchViewModel.spring, value: urls)
    }
}
