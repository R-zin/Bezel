import AppKit
import IOKit.ps
import SwiftUI

// MARK: - Battery

struct BatteryStatus: Equatable {
    var percentage: Int = 100
    var isCharging = false
    var isPluggedIn = true
    var hasBattery = false

    var symbolName: String {
        if !hasBattery { return "powerplug.fill" }
        if isCharging { return "battery.100percent.bolt" }
        switch percentage {
        case 88...: return "battery.100percent"
        case 63..<88: return "battery.75percent"
        case 38..<63: return "battery.50percent"
        case 13..<38: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    var tint: Color {
        if isCharging || (isPluggedIn && hasBattery) { return .green }
        if percentage <= 20 { return .red }
        return .white
    }

    var statusText: String {
        if !hasBattery { return "Power adapter" }
        if isCharging { return "Charging" }
        if isPluggedIn { return "Plugged in" }
        return "On battery"
    }
}

/// Live power-source state via IOKit. Fires `onPluggedIn` when external power connects.
@MainActor
final class BatteryMonitor: ObservableObject {
    @Published private(set) var status = BatteryStatus()
    var onPluggedIn: ((Int) -> Void)?

    private var runLoopSource: CFRunLoopSource?

    func start() {
        guard runLoopSource == nil else { return }
        refresh(notify: false)

        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            let monitor = Unmanaged<BatteryMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.refresh(notify: true) }
        }
        if let source = IOPSNotificationCreateRunLoopSource(callback, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = source
        }
    }

    func refresh(notify: Bool) {
        let previous = status
        let current = Self.readStatus()
        guard current != previous else { return }
        status = current
        if notify, current.hasBattery, !previous.isPluggedIn, current.isPluggedIn {
            onPluggedIn?(current.percentage)
        }
    }

    private static func readStatus() -> BatteryStatus {
        var result = BatteryStatus()
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
        else { return result }

        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(snapshot, source)?
                .takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
            else { continue }

            result.hasBattery = true
            let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
            let maximum = description[kIOPSMaxCapacityKey] as? Int ?? 100
            result.percentage = maximum > 0
                ? Int((Double(current) / Double(maximum) * 100).rounded())
                : current
            result.isCharging = description[kIOPSIsChargingKey] as? Bool ?? false
            if let state = description[kIOPSPowerSourceStateKey] as? String {
                result.isPluggedIn = state == kIOPSACPowerValue
            }
        }
        return result
    }
}

// MARK: - Countdown timer

@MainActor
final class CountdownTimer: ObservableObject {
    static let presets: [Int] = [1, 5, 10, 25]
    static let maximumDuration: TimeInterval = 99 * 60

    @Published private(set) var duration: TimeInterval = 5 * 60
    @Published private(set) var remaining: TimeInterval = 5 * 60
    @Published private(set) var isRunning = false

    var onFinish: (() -> Void)?

    private var endDate: Date?
    private var ticker: Timer?

    var progress: Double {
        duration > 0 ? remaining / duration : 0
    }

    func setDuration(minutes: Int) {
        setDuration(TimeInterval(minutes * 60))
    }

    func adjust(byMinutes minutes: Int) {
        if isRunning, let endDate {
            let newRemaining = min(Self.maximumDuration, max(1, endDate.timeIntervalSinceNow + TimeInterval(minutes * 60)))
            self.endDate = Date().addingTimeInterval(newRemaining)
            remaining = newRemaining
            duration = max(duration, newRemaining)
        } else {
            setDuration(remaining + TimeInterval(minutes * 60))
        }
    }

    func toggle() {
        isRunning ? pause() : start()
    }

    func start() {
        guard !isRunning, remaining > 0 else { return }
        endDate = Date().addingTimeInterval(remaining)
        isRunning = true
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    func pause() {
        guard isRunning else { return }
        tick()
        stopTicker()
    }

    func reset() {
        stopTicker()
        remaining = duration
    }

    static func format(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func setDuration(_ seconds: TimeInterval) {
        guard !isRunning else { return }
        let clamped = min(Self.maximumDuration, max(60, seconds))
        duration = clamped
        remaining = clamped
    }

    private func tick() {
        guard let endDate else { return }
        let newRemaining = max(0, endDate.timeIntervalSinceNow)
        if Int(newRemaining.rounded(.up)) != Int(remaining.rounded(.up)) || newRemaining == 0 {
            remaining = newRemaining
        }
        if newRemaining <= 0 {
            stopTicker()
            remaining = duration
            onFinish?()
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

struct BatterySymbol: View {
    let status: BatteryStatus

    var body: some View {
        Image(systemName: status.symbolName)
            .font(.system(size: 13, weight: .medium))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(status.tint)
    }
}

struct SystemHUDView: View {
    @ObservedObject var battery: BatteryMonitor
    @ObservedObject var timer: CountdownTimer

    var body: some View {
        HStack(spacing: 16) {
            BatteryGauge(status: battery.status)
                .frame(width: 104)
            Rectangle()
                .fill(Color.white.opacity(0.1))
                .frame(width: 1)
                .padding(.vertical, 8)
            TimerWidget(timer: timer)
                .frame(maxWidth: .infinity)
        }
    }
}

private struct BatteryGauge: View {
    let status: BatteryStatus

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.12), lineWidth: 7)
                if status.hasBattery {
                    Circle()
                        .trim(from: 0, to: CGFloat(status.percentage) / 100)
                        .stroke(status.tint, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(NotchViewModel.spring, value: status.percentage)
                }
                VStack(spacing: 1) {
                    Image(systemName: status.isCharging ? "bolt.fill" : status.symbolName)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(status.tint)
                    if status.hasBattery {
                        Text("\(status.percentage)%")
                            .font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
                    }
                }
            }
            .frame(width: 76, height: 76)

            Text(status.statusText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
        }
    }
}

private struct TimerWidget: View {
    @ObservedObject var timer: CountdownTimer

    var body: some View {
        VStack(spacing: 8) {
            Text(CountdownTimer.format(timer.remaining))
                .font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(timer.isRunning ? Color.orange : Color.white)
                .contentTransition(.numericText(countsDown: true))
                .animation(.default, value: timer.remaining)

            HStack(spacing: 6) {
                ForEach(CountdownTimer.presets, id: \.self) { minutes in
                    Button("\(minutes)m") { timer.setDuration(minutes: minutes) }
                        .buttonStyle(ChipButtonStyle(
                            tint: .orange,
                            isSelected: !timer.isRunning && timer.duration == TimeInterval(minutes * 60)
                        ))
                        .disabled(timer.isRunning)
                }
            }

            HStack(spacing: 20) {
                TransportButton(symbol: "minus", size: 12) { timer.adjust(byMinutes: -1) }
                TransportButton(symbol: timer.isRunning ? "pause.fill" : "play.fill", size: 16) {
                    timer.toggle()
                }
                TransportButton(symbol: "arrow.counterclockwise", size: 12) { timer.reset() }
                TransportButton(symbol: "plus", size: 12) { timer.adjust(byMinutes: 1) }
            }
        }
    }
}
