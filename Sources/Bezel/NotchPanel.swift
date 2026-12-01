import AppKit
import SwiftUI

/// Borderless, non-activating panel that floats above the menu bar on every Space,
/// including full-screen apps. Clicking it never steals focus from the active app.
final class NotchPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isMovable = false
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        // Start fully click-through; the pointer monitor enables events only over the island.
        ignoresMouseEvents = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Borderless windows are normally pushed below the menu bar; keep the exact frame.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Hosts the SwiftUI island. Responsible for:
/// - hit-testing only inside the visible island so everything else falls through,
/// - hover detection through an `NSTrackingArea` matching the current island shape,
/// - acting as the `NSDraggingDestination` for files dropped onto the notch.
final class NotchHostingView: NSHostingView<NotchContainerView> {
    weak var viewModel: NotchViewModel?
    private var hoverTrackingArea: NSTrackingArea?

    init(viewModel: NotchViewModel) {
        self.viewModel = viewModel
        super.init(rootView: NotchContainerView(viewModel: viewModel))
        configure()
    }

    required init(rootView: NotchContainerView) {
        super.init(rootView: rootView)
        configure()
    }

    required init?(coder: NSCoder) {
        return nil
    }

    private func configure() {
        sizingOptions = []
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        registerForDraggedTypes([.fileURL])
    }

    // MARK: Hit testing

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let window, let viewModel else { return nil }
        let local = superview.map { convert(point, from: $0) } ?? point
        let screenPoint = window.convertPoint(toScreen: convert(local, to: nil))
        guard viewModel.containsPointer(screenPoint) else { return nil }
        return super.hitTest(point)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Hover tracking

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        hoverTrackingArea = nil
        guard let window, let viewModel else { return }

        let windowRect = window.convertFromScreen(viewModel.interactiveRect)
        let rect = convert(windowRect, from: nil)
        let area = NSTrackingArea(
            rect: rect,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        viewModel?.hoverChanged(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        viewModel?.hoverChanged(false)
    }

    // MARK: Scroll shortcuts

    /// Vertical scroll over the island adjusts volume (⌥: brightness / scrubbing).
    /// Horizontal scrolls fall through so the shelf and clipboard carousels still scroll.
    override func scrollWheel(with event: NSEvent) {
        if viewModel?.handleScroll(event) == true {
            return
        }
        super.scrollWheel(with: event)
    }

    // MARK: NSDraggingDestination

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !Self.fileURLs(from: sender.draggingPasteboard).isEmpty else { return [] }
        viewModel?.dropTargetChanged(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.fileURLs(from: sender.draggingPasteboard).isEmpty ? [] : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        viewModel?.dropTargetChanged(false)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        !Self.fileURLs(from: sender.draggingPasteboard).isEmpty
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = Self.fileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        viewModel?.handleDrop(urls)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        viewModel?.dropTargetChanged(false)
    }

    private static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
    }
}
