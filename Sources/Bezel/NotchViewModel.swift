import AppKit
import Combine
import SwiftUI

enum NotchState: Equatable {
    case idle
    case peek
    case expanded
}

enum NotchTab: String, CaseIterable, Identifiable {
    case media
    case shelf
    case clipboard
    case calendar
    case system
    case focus
    case github

    var id: String { rawValue }

    /// Tabs shown in the left wing of the expanded header; the rest go in the right wing.
    static let leadingTabs: [NotchTab] = [.media, .shelf, .clipboard]
    static let trailingTabs: [NotchTab] = [.calendar, .system, .focus, .github]

    var symbol: String {
        switch self {
        case .media: return "music.note"
        case .shelf: return "tray.full.fill"
        case .clipboard: return "doc.on.clipboard.fill"
        case .calendar: return "calendar"
        case .system: return "gauge.with.dots.needle.33percent"
        case .focus: return "timer"
        case .github: return "arrow.triangle.pull"
        }
    }

    var title: String {
        switch self {
        case .media: return "Now Playing"
        case .shelf: return "Shelf"
        case .clipboard: return "Clipboard"
        case .calendar: return "Up Next"
        case .system: return "System"
        case .focus: return "Focus"
        case .github: return "GitHub"
        }
    }
}

/// Short-lived notifications shown in the peek pill.
enum PillNotification: Equatable {
    case charging(percentage: Int)
    case phaseComplete(FocusTimer.Phase)
    case github(text: String, isFailure: Bool)

    static func github(_ latest: GitHubLatestCI) -> PillNotification {
        switch latest.state {
        case .failure: return .github(text: "CI failed", isFailure: true)
        case .success: return .github(text: "CI passed", isFailure: false)
        case .pending: return .github(text: "CI running", isFailure: false)
        case .none, .inconclusive: return .github(text: "CI ended", isFailure: false)
        }
    }

    static func github(_ items: [GitHubItem]) -> PillNotification {
        let isFailure = items.contains { $0.kind == .ciFailure }
        guard items.count == 1, let item = items.first else {
            return .github(text: "\(items.count) new", isFailure: isFailure)
        }
        switch item.kind {
        case .pull: return .github(text: "New PR", isFailure: false)
        case .review: return .github(text: "Review", isFailure: false)
        case .ciSuccess: return .github(text: "CI passed", isFailure: false)
        case .ciFailure: return .github(text: "CI failed", isFailure: true)
        }
    }
}

/// Single source of truth for the island: visual state, selected tab, transient pills,
/// and the feature modules. All transitions animate with the shared spring.
@MainActor
final class NotchViewModel: ObservableObject {
    static let spring = Animation.spring(response: 0.35, dampingFraction: 0.78)

    @Published private(set) var state: NotchState = .idle
    @Published var selectedTab: NotchTab = .media
    @Published private(set) var geometry: NotchGeometry
    @Published private(set) var pill: PillNotification?
    @Published private(set) var levelHUD: LevelHUD?
    @Published private(set) var toast: String?
    @Published private(set) var isDropTargeted = false

    let media = MediaController()
    let shelf = ShelfStore()
    let battery = BatteryMonitor()
    let focus = FocusTimer()
    let privacy = PrivacyMonitor()
    let clipboard = ClipboardStore()
    let calendar = CalendarMonitor()
    let system = SystemControl()
    let dropActions = DropActionRunner()
    let github = GitHubMonitor()

    /// Called after every state change so the window layer can refresh hit-testing.
    var onStateChange: ((NotchState) -> Void)?
    /// Opens the Settings window, which lives outside the island.
    var onOpenSettings: (() -> Void)?

    private var isHovering = false
    private var pointerInside = false
    private var isExpandRequested = false
    private var isFileDragActive = false
    private var isInteractionLocked = false
    private var mediaIsPlaying = false
    private var focusIsRunning = false
    private var privacyIsActive = false
    private var meetingIsImminent = false

    private var collapseTask: Task<Void, Never>?
    private var pillTask: Task<Void, Never>?
    private var levelTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    init() {
        geometry = NotchGeometry.detect()

        media.$track
            .map { $0?.isPlaying == true }
            .removeDuplicates()
            .sink { [weak self] playing in
                self?.mediaIsPlaying = playing
                self?.recompute()
            }
            .store(in: &cancellables)

        focus.$isRunning
            .removeDuplicates()
            .sink { [weak self] running in
                self?.focusIsRunning = running
                self?.recompute()
            }
            .store(in: &cancellables)

        privacy.$isMicInUse
            .combineLatest(privacy.$isCameraInUse)
            .map { $0 || $1 }
            .removeDuplicates()
            .sink { [weak self] active in
                self?.privacyIsActive = active
                self?.recompute()
            }
            .store(in: &cancellables)

        calendar.$imminentMeeting
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak self] imminent in
                self?.meetingIsImminent = imminent
                self?.recompute()
            }
            .store(in: &cancellables)

        // CPU / network sampling only while the System tab is actually on screen.
        $state
            .combineLatest($selectedTab)
            .map { $0 == .expanded && $1 == .system }
            .removeDuplicates()
            .sink { [weak self] visible in
                self?.system.setSampling(visible)
            }
            .store(in: &cancellables)

        battery.onPluggedIn = { [weak self] percentage in
            self?.showPill(.charging(percentage: percentage))
        }

        focus.onPhaseComplete = { [weak self] finished in
            NSSound(named: finished == .focus ? "Glass" : "Hero")?.play()
            self?.showPill(.phaseComplete(finished))
        }

        github.onNewItems = { [weak self] items in
            guard let self, self.github.showInNotch else { return }
            self.showPill(.github(items), duration: .seconds(4))
        }

        github.onLatestCIChange = { [weak self] latest in
            guard let self, self.github.showInNotch else { return }
            self.showPill(.github(latest), duration: .seconds(4))
        }

        github.$showInNotch
            .sink { [weak self] visible in
                guard let self, !visible, self.selectedTab == .github else { return }
                self.selectedTab = .media
            }
            .store(in: &cancellables)
    }

    func start() {
        media.start()
        battery.start()
        privacy.start()
        clipboard.start()
        calendar.start()
        github.start()
    }

    // MARK: Geometry & hit testing

    var interactiveRect: CGRect {
        geometry.islandScreenRect(for: state)
    }

    /// Slightly generous hit region; extended upward so the very top pixel row counts.
    func containsPointer(_ point: CGPoint) -> Bool {
        let rect = interactiveRect
        let padded = CGRect(x: rect.minX - 1, y: rect.minY - 1, width: rect.width + 2, height: rect.height + 6)
        return padded.contains(point)
    }

    func refreshGeometry() {
        let detected = NotchGeometry.detect()
        guard detected != geometry else { return }
        geometry = detected
        onStateChange?(state)
    }

    // MARK: Hover / click

    func hoverChanged(_ inside: Bool) {
        pointerInside = inside
        if inside {
            cancelScheduledCollapse()
            if !isHovering {
                isHovering = true
                recompute()
            }
        } else {
            scheduleCollapse()
        }
    }

    func expand(tab: NotchTab? = nil) {
        cancelScheduledCollapse()
        if let tab, tab != selectedTab {
            withAnimation(Self.spring) { selectedTab = tab }
        }
        isExpandRequested = true
        recompute()
    }

    /// Opens the tab behind whatever the peek is showing. `trailing` says which wing was
    /// clicked, since music (left) and the focus timer (right) can share the peek.
    func expandFromPeek(trailing: Bool) {
        expand(tab: Self.peekTab(
            trailing: trailing,
            hud: levelHUD,
            pill: pill,
            hasMeeting: calendar.imminentMeeting != nil,
            hasTrack: media.track != nil,
            focusActive: focus.isActive,
            privacyActive: privacy.isActive
        ))
    }

    /// Mirrors the priority order of `PeekView`. `nil` keeps the last-used tab.
    static func peekTab(
        trailing: Bool,
        hud: LevelHUD?,
        pill: PillNotification?,
        hasMeeting: Bool,
        hasTrack: Bool,
        focusActive: Bool,
        privacyActive: Bool
    ) -> NotchTab? {
        if let hud {
            if case .scrub = hud.kind { return .media }
            return .system
        }
        switch pill {
        case .charging: return .system
        case .phaseComplete: return .focus
        case .github: return .github
        case nil: break
        }
        if hasMeeting { return .calendar }
        if focusActive && (trailing || !hasTrack) { return .focus }
        if hasTrack { return .media }
        return privacyActive ? .system : nil
    }

    func toggleExpanded() {
        if state == .expanded {
            collapse()
        } else {
            expand()
        }
    }

    /// Immediate collapse (click outside, menu command).
    func collapse() {
        cancelScheduledCollapse()
        guard !isInteractionLocked else { return }
        isExpandRequested = false
        isHovering = pointerInside
        recompute()
    }

    /// Prevents auto-collapse while a system UI (share picker) is anchored to the island.
    func setInteractionLocked(_ locked: Bool) {
        isInteractionLocked = locked
        if !locked && !pointerInside {
            scheduleCollapse()
        }
    }

    // MARK: Scroll shortcuts

    /// Vertical scroll over the island: output volume, or display brightness while holding ⌥
    /// (track scrubbing when the display has no controllable backlight).
    /// Returns false for mostly horizontal scrolls so carousels keep working.
    func handleScroll(_ event: NSEvent) -> Bool {
        let deltaX = event.scrollingDeltaX
        let deltaY = event.scrollingDeltaY
        guard abs(deltaY) > abs(deltaX), deltaY != 0 else { return false }

        // Fingers moving up always means "more", regardless of natural scrolling.
        let directional = event.isDirectionInvertedFromDevice ? -deltaY : deltaY
        let step = Float(event.hasPreciseScrollingDeltas ? directional / 400 : directional / 16)

        if event.modifierFlags.contains(.option) {
            if let brightness = system.adjustBrightness(by: step) {
                showLevel(LevelHUD(kind: .brightness, value: Double(brightness)))
            } else {
                let seconds = Double(step) * 120
                if let progress = media.nudge(bySeconds: seconds) {
                    showLevel(LevelHUD(kind: .scrub(seconds: seconds), value: progress))
                }
            }
        } else {
            let volume = system.adjustVolume(by: step)
            showLevel(LevelHUD(kind: .volume, value: Double(volume)))
        }
        return true
    }

    private func showLevel(_ hud: LevelHUD) {
        levelTask?.cancel()
        if levelHUD == nil {
            withAnimation(Self.spring) { levelHUD = hud }
        } else {
            levelHUD = hud
        }
        recompute()
        levelTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled, let self else { return }
            withAnimation(Self.spring) { self.levelHUD = nil }
            self.recompute()
        }
    }

    // MARK: File dragging & drop actions

    func fileDragApproached() {
        guard !isFileDragActive else { return }
        isFileDragActive = true
        expand(tab: .shelf)
    }

    func fileDragEnded() {
        guard isFileDragActive else { return }
        isFileDragActive = false
        if !pointerInside {
            scheduleCollapse()
        }
    }

    func dropTargetChanged(_ targeted: Bool) {
        guard targeted != isDropTargeted else { return }
        withAnimation(Self.spring) { isDropTargeted = targeted }
        if targeted {
            isFileDragActive = true
            expand(tab: .shelf)
        }
    }

    func handleDrop(_ urls: [URL]) {
        withAnimation(Self.spring) {
            shelf.add(urls)
            selectedTab = .shelf
            isDropTargeted = false
        }
        isFileDragActive = false
        expand(tab: .shelf)
    }

    func runDropAction(_ action: DropAction) {
        dropActions.run(action, shelf: shelf) { [weak self] message in
            self?.showToast(message)
        }
    }

    func openSettings() {
        collapse()
        onOpenSettings?()
    }

    // MARK: Pills & toasts

    func showPill(_ notification: PillNotification, duration: Duration = .seconds(2.5)) {
        pillTask?.cancel()
        withAnimation(Self.spring) { pill = notification }
        recompute()
        pillTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self else { return }
            withAnimation(Self.spring) { self.pill = nil }
            self.recompute()
        }
    }

    /// Brief confirmation shown at the bottom of the expanded island.
    func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(Self.spring) { toast = message }
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(2200))
            guard !Task.isCancelled, let self else { return }
            withAnimation(Self.spring) { self.toast = nil }
        }
    }

    // MARK: State machine

    private var hasLiveActivity: Bool {
        pill != nil || levelHUD != nil || mediaIsPlaying || focusIsRunning || privacyIsActive || meetingIsImminent
    }

    private func scheduleCollapse() {
        cancelScheduledCollapse()
        let delay: Duration = state == .expanded ? .milliseconds(600) : .milliseconds(300)
        collapseTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.performScheduledCollapse()
        }
    }

    private func cancelScheduledCollapse() {
        collapseTask?.cancel()
        collapseTask = nil
    }

    private func performScheduledCollapse() {
        guard !pointerInside, !isInteractionLocked, !isDropTargeted else { return }
        if isFileDragActive {
            // The drag is still in flight; keep the shelf open until the mouse is released.
            if NSEvent.pressedMouseButtons != 0 { return }
            isFileDragActive = false
        }
        isExpandRequested = false
        isHovering = false
        recompute()
    }

    private func recompute() {
        let newState: NotchState
        if isExpandRequested {
            newState = .expanded
        } else if isHovering || hasLiveActivity {
            newState = .peek
        } else {
            newState = .idle
        }
        guard newState != state else { return }
        withAnimation(Self.spring) { state = newState }
        onStateChange?(newState)
    }
}
