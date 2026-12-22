import AppKit
import Foundation
import PDFKit
import ServiceManagement
import Testing
@testable import Bezel

// MARK: - Calendar: meeting links & countdowns

@Suite struct MeetingLinkParserTests {
    @Test(arguments: [
        ("Join: https://us02web.zoom.us/j/81234567890?pwd=abc123", "Zoom", "https://us02web.zoom.us/j/81234567890?pwd=abc123"),
        ("https://meet.google.com/abc-defg-hij", "Google Meet", "https://meet.google.com/abc-defg-hij"),
        ("<https://teams.microsoft.com/l/meetup-join/19%3ameeting_x%40thread.v2/0>", "Teams", "https://teams.microsoft.com/l/meetup-join/19%3ameeting_x%40thread.v2/0"),
        ("Webex: https://acme.webex.com/meet/jane.", "Webex", "https://acme.webex.com/meet/jane"),
    ])
    func findsSupportedServices(text: String, service: String, url: String) {
        let match = MeetingLinkParser.firstLink(in: text)
        #expect(match?.service == service)
        #expect(match?.url.absoluteString == url)
    }

    @Test func ignoresOtherLinks() {
        #expect(MeetingLinkParser.firstLink(in: "Agenda at https://example.com/zoom.us/notes") == nil)
        #expect(MeetingLinkParser.firstLink(in: "Room 4B, no link") == nil)
    }

    @Test func countdownWording() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        func meeting(startingIn seconds: TimeInterval) -> UpcomingMeeting {
            UpcomingMeeting(
                id: "x", title: "Weekly Sync",
                start: now.addingTimeInterval(seconds), end: now.addingTimeInterval(seconds + 1800),
                joinURL: nil, service: nil, calendarColor: nil
            )
        }
        #expect(meeting(startingIn: 4 * 60).countdown(at: now) == "in 4m")
        #expect(meeting(startingIn: 30).countdown(at: now) == "in <1m")
        #expect(meeting(startingIn: -10).countdown(at: now) == "now")
        #expect(meeting(startingIn: -3 * 60).countdown(at: now) == "started 3m ago")
        #expect(meeting(startingIn: 4 * 60).shortCountdown(at: now) == "4m")
        #expect(meeting(startingIn: -60).shortCountdown(at: now) == "Now")
    }
}

// MARK: - Clipboard: hex colors

@MainActor
@Suite struct ClipboardColorTests {
    @Test func parsesShortLongAndAlphaHex() throws {
        let red = try #require(ClipboardStore.color(fromHex: "#F00"))
        #expect(abs(red.redComponent - 1) < 0.001 && red.greenComponent < 0.001)

        let teal = try #require(ClipboardStore.color(fromHex: "1abc9c"))
        #expect(abs(teal.greenComponent - 188.0 / 255) < 0.001)

        let translucent = try #require(ClipboardStore.color(fromHex: "#00000080"))
        #expect(abs(translucent.alphaComponent - 128.0 / 255) < 0.001)
    }

    @Test func rejectsInvalidHex() {
        #expect(ClipboardStore.color(fromHex: "#12") == nil)
        #expect(ClipboardStore.color(fromHex: "zzzzzz") == nil)
    }
}

@MainActor
@Suite struct ClipboardClassificationTests {
    @Test(arguments: ["123456", "404", "cafe", "deadbeef", "  indented line\n"])
    func keepsCodesAndTextExactlyAsCopied(input: String) {
        guard case .text(let text) = ClipboardStore.classify(input) else {
            Issue.record("\(input) should stay plain text")
            return
        }
        #expect(text == input)
    }

    @Test func detectsHashColorsWithoutRewritingThem() {
        guard case .color(let hex, _) = ClipboardStore.classify("#1abc9c") else {
            Issue.record("expected a color")
            return
        }
        #expect(hex == "#1abc9c")
    }
}

// MARK: - Peek clicks & first-run question

@MainActor
@Suite struct PeekTabTests {
    private func tab(
        trailing: Bool = false, pill: PillNotification? = nil, meeting: Bool = false,
        track: Bool = false, focus: Bool = false, privacy: Bool = false
    ) -> NotchTab? {
        NotchViewModel.peekTab(
            trailing: trailing, hud: nil, pill: pill, hasMeeting: meeting,
            hasTrack: track, focusActive: focus, privacyActive: privacy
        )
    }

    @Test func opensWhatThePeekShows() {
        #expect(tab(meeting: true, track: true) == .calendar)
        #expect(tab(focus: true) == .focus)
        #expect(tab(track: true, focus: true) == .media)
        #expect(tab(trailing: true, track: true, focus: true) == .focus)
        #expect(tab(pill: .phaseComplete(.focus), meeting: true) == .focus)
        #expect(tab(privacy: true) == .system)
        #expect(tab() == nil)
    }
}

@MainActor
@Suite struct LaunchAtLoginTests {
    @Test func asksOnlyOnceAndOnlyWhenUndecided() {
        func ask(installed: Bool = true, status: SMAppService.Status = .notRegistered,
                 asked: Bool = false, optedOut: Bool = false) -> Bool {
            LaunchAtLogin.shouldAsk(isInstalled: installed, status: status, asked: asked, optedOut: optedOut)
        }
        #expect(ask())
        #expect(!ask(installed: false))
        #expect(!ask(status: .enabled))
        #expect(!ask(status: .requiresApproval))
        #expect(!ask(asked: true))
        #expect(!ask(optedOut: true))
    }
}

// MARK: - Focus timer

@MainActor
@Suite struct FocusTimerTests {
    @Test func startsAsFullFocusSession() {
        let timer = FocusTimer()
        #expect(timer.phase == .focus)
        #expect(timer.remaining == 25 * 60)
        #expect(!timer.isActive)
    }

    @Test func skipAndResetCycleThroughPhases() {
        let timer = FocusTimer()
        timer.skip()
        #expect(timer.phase == .shortBreak)
        #expect(timer.remaining == 5 * 60)
        timer.skip()
        #expect(timer.phase == .focus)
        timer.select(.shortBreak)
        timer.reset()
        #expect(timer.phase == .focus && timer.remaining == 25 * 60 && !timer.isRunning)
    }

    @Test func pauseKeepsProgress() {
        let timer = FocusTimer()
        timer.start()
        #expect(timer.isRunning)
        timer.pause()
        #expect(!timer.isRunning)
        timer.reset()
    }
}

// MARK: - Drop actions: OCR, zip, PDF

@MainActor
@Suite(.serialized) struct DropActionTests {
    private let directory: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BezelTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private func writeImage(text: String, name: String) throws -> URL {
        let size = NSSize(width: 900, height: 220)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        (text as NSString).draw(
            at: NSPoint(x: 40, y: 80),
            withAttributes: [.font: NSFont.systemFont(ofSize: 64, weight: .bold), .foregroundColor: NSColor.black]
        )
        image.unlockFocus()
        let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let png = try #require(rep.representation(using: .png, properties: [:]))
        let url = directory.appendingPathComponent(name)
        try png.write(to: url)
        return url
    }

    private func writeText(_ text: String, name: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func offersActionsByContent() throws {
        let runner = DropActionRunner()
        let image = try writeImage(text: "Hi", name: "a.png")
        let note = try writeText("hello", name: "b.txt")
        let folder = directory.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        #expect(runner.availableActions(for: [image]) == [.extractText, .convertToPDF])
        #expect(runner.availableActions(for: [note]) == [.convertToPDF])
        #expect(runner.availableActions(for: [folder]) == [.zipAndShare])
        #expect(runner.availableActions(for: [image, note]) == [.extractText, .zipAndShare, .convertToPDF])
        #expect(runner.availableActions(for: []).isEmpty)
    }

    @Test func extractsTextFromImage() async throws {
        let image = try writeImage(text: "BEZEL OCR 2026", name: "ocr.png")
        let text = try await DropActionRunner.recognizeText(in: [image])
        #expect(text.uppercased().contains("BEZEL"))
        #expect(text.contains("2026"))
    }

    @Test func zipsFilesAndFolders() async throws {
        let first = try writeText("one", name: "one.txt")
        let folder = directory.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try writeText("two", name: "nested/two.txt")

        let archive = try await DropActionRunner.zip([first, folder])
        #expect(archive.pathExtension == "zip")

        let listing = Process()
        let pipe = Pipe()
        listing.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
        listing.arguments = ["-1", archive.path]
        listing.standardOutput = pipe
        try listing.run()
        listing.waitUntilExit()
        let names = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(names.contains("one.txt"))
        #expect(names.contains("nested/two.txt"))
        try? FileManager.default.removeItem(at: archive)
    }

    @Test func convertsImagesAndTextToOnePDF() async throws {
        let image = try writeImage(text: "Page", name: "page.png")
        let longText = (1...400).map { "Line \($0) of a long text file." }.joined(separator: "\n")
        let note = try writeText(longText, name: "notes.txt")

        let result = try await DropActionRunner.makePDF(from: [image, note])
        let pdf = try #require(PDFDocument(url: result.url))
        #expect(result.pages == pdf.pageCount)
        #expect(pdf.pageCount >= 3) // 1 image page + several paginated text pages
        #expect(pdf.page(at: pdf.pageCount - 1)?.string?.contains("Line 400") == true)
        try? FileManager.default.removeItem(at: result.url)
    }

    @Test func convertsHTMLAndNonASCIIText() async throws {
        let page = try writeText("<html><body><p>Web page body</p></body></html>", name: "page.html")
        let markup = try writeText("<html><body>literal markup</body></html>", name: "markup.txt")
        let accented = try writeText("Café déjà vu", name: "accents.txt")

        let result = try await DropActionRunner.makePDF(from: [page, markup, accented])
        let pdf = try #require(PDFDocument(url: result.url))
        let text = try #require(pdf.string)
        #expect(text.contains("Web page body"))
        #expect(text.contains("literal markup"))
        #expect(text.contains("Café déjà vu"))
        try? FileManager.default.removeItem(at: result.url)
    }
}
