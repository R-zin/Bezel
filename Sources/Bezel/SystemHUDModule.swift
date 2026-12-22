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
