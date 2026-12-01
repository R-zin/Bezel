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
    case hud

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .media: return "music.note"
        case .shelf: return "tray.full.fill"
        case .hud: return "timer"
        }
    }

    var title: String {
        switch self {
        case .media: return "Now Playing"
        case .shelf: return "Shelf"
        case .hud: return "System"
        }
    }
}

/// Short-lived notifications shown in the peek pill.
enum PillNotification: Equatable {
    case charging(percentage: Int)
    case timerDone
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
    @Published private(set) var isDropTargeted = false

    let media = MediaController()
    let shelf = ShelfStore()
    let battery = BatteryMonitor()
    let timer = CountdownTimer()

    /// Called after every state change so the window layer can refresh hit-testing.
    var onStateChange: ((NotchState) -> Void)?

    private var isHovering = false
    private var pointerInside = false
    private var isExpandRequested = false
    private var isFileDragActive = false
    private var isInteractionLocked = false
    private var mediaIsPlaying = false
    private var timerIsRunning = false

    private var collapseTask: Task<Void, Never>?
    private var pillTask: Task<Void, Never>?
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

        timer.$isRunning
            .removeDuplicates()
            .sink { [weak self] running in
                self?.timerIsRunning = running
                self?.recompute()
            }
            .store(in: &cancellables)

        battery.onPluggedIn = { [weak self] percentage in
            self?.showPill(.charging(percentage: percentage))
        }

        timer.onFinish = { [weak self] in
            NSSound(named: "Glass")?.play()
            self?.showPill(.timerDone)
        }
    }

    func start() {
        media.start()
        battery.start()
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

    // MARK: File dragging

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

    // MARK: Pills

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

    // MARK: State machine

    private var hasLiveActivity: Bool {
        pill != nil || mediaIsPlaying || timerIsRunning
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
