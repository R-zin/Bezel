import AppKit
import SwiftUI

@main
enum BezelMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

/// Owns the notch panel, the status-bar menu and the global pointer monitors that keep
/// the island click-through everywhere except over its visible shape.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let viewModel: NotchViewModel
    private let settingsWindow: SettingsWindowController
    private var panel: NotchPanel?
    private var hostingView: NotchHostingView?
    private var statusItem: NSStatusItem?
    private var launchAtLoginItem: NSMenuItem?
    private var eventMonitors: [Any] = []
    private var pointerInside = false
    private var dragChangeCountAtMouseDown = NSPasteboard(name: .drag).changeCount

    override init() {
        viewModel = NotchViewModel()
        settingsWindow = SettingsWindowController(github: viewModel.github)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupPanel()
        setupStatusItem()
        installEventMonitors()

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout() }
        }

        viewModel.onOpenSettings = { [weak self] in self?.settingsWindow.show() }
        viewModel.start()
        // Deferred so the island is on screen before the first-run question blocks.
        DispatchQueue.main.async { LaunchAtLogin.askIfAppropriate() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        eventMonitors.forEach(NSEvent.removeMonitor)
        eventMonitors.removeAll()
    }

    // MARK: Panel

    private func setupPanel() {
        let frame = viewModel.geometry.panelFrame
        let panel = NotchPanel(contentRect: frame)
        let hosting = NotchHostingView(viewModel: viewModel)
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()

        self.panel = panel
        self.hostingView = hosting

        viewModel.onStateChange = { [weak self] _ in
            self?.stateDidChange()
        }
        stateDidChange()
    }

    private func relayout() {
        viewModel.refreshGeometry()
        guard let panel else { return }
        panel.setFrame(viewModel.geometry.panelFrame, display: true)
        panel.orderFrontRegardless()
        stateDidChange()
    }

    private func stateDidChange() {
        hostingView?.updateTrackingAreas()
        updatePointerState()
    }

    /// Enables mouse events only while the pointer is over the island, so clicks anywhere
    /// else in the (larger, transparent) panel go straight to the menu bar beneath it.
    private func updatePointerState() {
        let inside = viewModel.containsPointer(NSEvent.mouseLocation)
        panel?.ignoresMouseEvents = !inside
        if inside != pointerInside {
            pointerInside = inside
            viewModel.hoverChanged(inside)
        }
    }

    // MARK: Event monitors

    private func installEventMonitors() {
        let pointerMask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]

        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: pointerMask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handlePointer(event) }
        }) {
            eventMonitors.append(monitor)
        }

        if let monitor = NSEvent.addLocalMonitorForEvents(matching: pointerMask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handlePointer(event) }
            return event
        }) {
            eventMonitors.append(monitor)
        }

        let downMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: downMask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.handleOutsideClick() }
        }) {
            eventMonitors.append(monitor)
        }

        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.recordDragPasteboard() }
            return event
        }) {
            eventMonitors.append(monitor)
        }

        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.viewModel.fileDragEnded() }
        }) {
            eventMonitors.append(monitor)
        }
    }

    private func handlePointer(_ event: NSEvent) {
        if event.type == .leftMouseDragged {
            detectFileDrag()
        }
        updatePointerState()
    }

    private func handleOutsideClick() {
        recordDragPasteboard()
        let location = NSEvent.mouseLocation
        if viewModel.state == .expanded && !viewModel.containsPointer(location) {
            viewModel.collapse()
        }
    }

    private func recordDragPasteboard() {
        dragChangeCountAtMouseDown = NSPasteboard(name: .drag).changeCount
    }

    /// A drag that started after the last mouse-down and carries file URLs is a file
    /// drag. When it nears the notch, open the shelf so the drop can land on the island.
    private func detectFileDrag() {
        let pasteboard = NSPasteboard(name: .drag)
        guard pasteboard.changeCount != dragChangeCountAtMouseDown,
              pasteboard.types?.contains(.fileURL) == true
        else { return }

        if viewModel.geometry.dragActivationRect.contains(NSEvent.mouseLocation) {
            viewModel.fileDragApproached()
            panel?.ignoresMouseEvents = false
        }
    }

    // MARK: Status item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "capsule.fill", accessibilityDescription: "Bezel")
            button.image?.isTemplate = true
        }

        let menu = NSMenu()
        menu.addItem(makeItem("Open Island", action: #selector(openIsland)))
        menu.addItem(makeItem("Open Shelf", action: #selector(openShelf)))
        menu.addItem(makeItem("Clear Shelf", action: #selector(clearShelf)))
        menu.addItem(.separator())
        let loginItem = makeItem("Launch at Login", action: #selector(toggleLaunchAtLogin))
        menu.addItem(loginItem)
        launchAtLoginItem = loginItem
        menu.addItem(makeItem("Settings…", action: #selector(openSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(makeItem("Quit Bezel", action: #selector(quit), key: "q"))
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    private func makeItem(_ title: String, action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func openIsland() {
        viewModel.expand()
    }

    @objc private func openShelf() {
        viewModel.expand(tab: .shelf)
    }

    @objc private func clearShelf() {
        viewModel.shelf.clear()
    }

    @objc private func openSettings() {
        settingsWindow.show()
    }

    @objc private func toggleLaunchAtLogin() {
        LaunchAtLogin.setEnabled(!LaunchAtLogin.isEnabled)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        launchAtLoginItem?.state = LaunchAtLogin.isEnabled ? .on : .off
        launchAtLoginItem?.title = LaunchAtLogin.requiresApproval
            ? "Launch at Login (Approve in Settings…)"
            : "Launch at Login"
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
