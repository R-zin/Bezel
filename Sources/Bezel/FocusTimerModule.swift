import AppKit
import SwiftUI

/// Pomodoro cycle: 25 minutes of focus, then a 5 minute break, repeating.
/// When a phase ends the next one starts automatically.
@MainActor
final class FocusTimer: ObservableObject {
    enum Phase: Equatable {
        case focus
        case shortBreak

        var duration: TimeInterval {
            switch self {
            case .focus: return 25 * 60
            case .shortBreak: return 5 * 60
            }
        }

        var title: String {
            switch self {
            case .focus: return "Focus"
            case .shortBreak: return "Break"
            }
        }

        var symbol: String {
            switch self {
            case .focus: return "brain.head.profile"
            case .shortBreak: return "cup.and.saucer.fill"
            }
        }

        var tint: Color {
            switch self {
            case .focus: return Color(red: 1.0, green: 0.42, blue: 0.29)
            case .shortBreak: return Color(red: 0.30, green: 0.85, blue: 0.55)
            }
        }

        var next: Phase { self == .focus ? .shortBreak : .focus }
    }

    @Published private(set) var phase: Phase = .focus
    @Published private(set) var remaining: TimeInterval = Phase.focus.duration
    @Published private(set) var isRunning = false
    @Published private(set) var completedSessions = 0

    /// Called with the phase that just finished.
    var onPhaseComplete: ((Phase) -> Void)?

    private var endDate: Date?
    private var ticker: Timer?

    /// Elapsed fraction of the current phase (0 → 1).
    var progress: Double {
        1 - remaining / phase.duration
    }

    /// Running, or paused part-way through a phase.
    var isActive: Bool {
        isRunning || remaining < phase.duration
    }

    func toggle() {
        isRunning ? pause() : start()
    }

    func start() {
        guard !isRunning else { return }
        if remaining <= 0 {
            remaining = phase.duration
        }
        endDate = Date().addingTimeInterval(remaining)
        isRunning = true
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    func pause() {
        guard isRunning else { return }
        tick()
        stopTicker()
    }

    /// Back to a fresh, stopped focus session.
    func reset() {
        stopTicker()
        phase = .focus
        remaining = Phase.focus.duration
    }

    /// Ends the current phase early and moves to the next one, keeping the running state.
    func skip() {
        let wasRunning = isRunning
        stopTicker()
        advance(notify: false)
        if wasRunning {
            start()
        }
    }

    /// Picks a phase while stopped.
    func select(_ newPhase: Phase) {
        guard !isRunning else { return }
        phase = newPhase
        remaining = newPhase.duration
    }

    static func format(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func tick() {
        guard let endDate else { return }
        let newRemaining = max(0, endDate.timeIntervalSinceNow)
        if Int(newRemaining.rounded(.up)) != Int(remaining.rounded(.up)) || newRemaining == 0 {
            remaining = newRemaining
        }
        if newRemaining <= 0 {
            stopTicker()
            advance(notify: true)
            start()
        }
    }

    private func advance(notify: Bool) {
        let finished = phase
        if finished == .focus && notify {
            completedSessions += 1
        }
        phase = finished.next
        remaining = phase.duration
        if notify {
            onPhaseComplete?(finished)
        }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
        endDate = nil
        isRunning = false
    }
}

// MARK: - Views

struct FocusRing: View {
    let progress: Double
    let tint: Color
    var lineWidth: CGFloat = 2.5

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.18), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, progress)))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .animation(.linear(duration: 0.25), value: progress)
        .animation(NotchViewModel.spring, value: tint)
    }
}

struct FocusTimerView: View {
    @ObservedObject var focus: FocusTimer

    var body: some View {
        HStack(spacing: 20) {
            ZStack {
                FocusRing(progress: focus.progress, tint: focus.phase.tint, lineWidth: 7)
                VStack(spacing: 1) {
                    Image(systemName: focus.phase.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(focus.phase.tint)
                    Text(FocusTimer.format(focus.remaining))
                        .font(.system(size: 19, weight: .semibold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText(countsDown: true))
                        .animation(.default, value: focus.remaining)
                }
            }
            .frame(width: 104, height: 104)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    ForEach([FocusTimer.Phase.focus, .shortBreak], id: \.title) { phase in
                        Button("\(phase.title) \(Int(phase.duration / 60))m") {
                            withAnimation(NotchViewModel.spring) { focus.select(phase) }
                        }
                        .buttonStyle(ChipButtonStyle(tint: phase.tint, isSelected: focus.phase == phase))
                        .disabled(focus.isRunning && focus.phase != phase)
                    }
                }

                HStack(spacing: 18) {
                    TransportButton(symbol: "arrow.counterclockwise", size: 13) {
                        withAnimation(NotchViewModel.spring) { focus.reset() }
                    }
                    .help("Reset")
                    TransportButton(symbol: focus.isRunning ? "pause.fill" : "play.fill", size: 20) {
                        focus.toggle()
                    }
                    .help(focus.isRunning ? "Pause" : "Start")
                    TransportButton(symbol: "forward.end.fill", size: 13) {
                        withAnimation(NotchViewModel.spring) { focus.skip() }
                    }
                    .help("Skip to \(focus.phase.next.title.lowercased())")
                }

                HStack(spacing: 5) {
                    ForEach(0..<4, id: \.self) { index in
                        Circle()
                            .fill(index < focus.completedSessions % 4 || (focus.completedSessions > 0 && focus.completedSessions % 4 == 0)
                                  ? FocusTimer.Phase.focus.tint : Color.white.opacity(0.2))
                            .frame(width: 6, height: 6)
                    }
                    Text(focus.completedSessions == 1 ? "1 session" : "\(focus.completedSessions) sessions")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                        .padding(.leading, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
