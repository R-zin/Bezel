import AppKit
import AudioToolbox
import CoreAudio
import Darwin
import SwiftUI

// MARK: - CoreAudio helpers

/// Thin wrappers over `AudioObjectGetPropertyData` / `AudioObjectSetPropertyData`.
/// Shared by the volume control here and the microphone mute toggle in `PrivacyMonitor`.
enum CoreAudioProperty {
    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func has(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        return AudioObjectHasProperty(object, &address)
    }

    static func isSettable(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        guard has(object, address) else { return false }
        var address = address
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(object, &address, &settable) == noErr && settable.boolValue
    }

    static func get<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, as type: T.Type, default value: T) -> T? {
        guard has(object, address) else { return nil }
        var address = address
        var result = value
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &result) { buffer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer.baseAddress!)
        }
        return status == noErr ? result : nil
    }

    @discardableResult
    static func set<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, to value: T) -> Bool {
        guard isSettable(object, address) else { return false }
        var address = address
        var value = value
        let size = UInt32(MemoryLayout<T>.size)
        return withUnsafeBytes(of: &value) { buffer in
            AudioObjectSetPropertyData(object, &address, 0, nil, size, buffer.baseAddress!)
        } == noErr
    }

    static func defaultDevice(input: Bool) -> AudioObjectID? {
        let selector = input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        let device = get(
            AudioObjectID(kAudioObjectSystemObject),
            address(selector),
            as: AudioObjectID.self,
            default: AudioObjectID(kAudioObjectUnknown)
        )
        guard let device, device != AudioObjectID(kAudioObjectUnknown) else { return nil }
        return device
    }
}

/// System output volume through `kAudioHardwareServiceDeviceProperty_VirtualMainVolume`.
enum SystemVolume {
    private static let volumeAddress = CoreAudioProperty.address(
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        scope: kAudioDevicePropertyScopeOutput
    )
    private static let muteAddress = CoreAudioProperty.address(
        kAudioDevicePropertyMute,
        scope: kAudioDevicePropertyScopeOutput
    )

    static func get() -> Float? {
        guard let device = CoreAudioProperty.defaultDevice(input: false) else { return nil }
        return CoreAudioProperty.get(device, volumeAddress, as: Float32.self, default: 0)
    }

    @discardableResult
    static func set(_ volume: Float) -> Bool {
        guard let device = CoreAudioProperty.defaultDevice(input: false) else { return false }
        let clamped = min(1, max(0, volume))
        let didSet = CoreAudioProperty.set(device, volumeAddress, to: Float32(clamped))
        // Raising the volume should also un-mute, like the hardware volume keys.
        if clamped > 0, CoreAudioProperty.get(device, muteAddress, as: UInt32.self, default: 0) == 1 {
            CoreAudioProperty.set(device, muteAddress, to: UInt32(0))
        }
        return didSet
    }
}

// MARK: - Display brightness

/// Built-in display brightness via the DisplayServices framework (the same private API the
/// brightness keys use), loaded at runtime. Returns nil when unavailable, e.g. on external
/// monitors, so callers can fall back to another action.
enum DisplayBrightness {
    private typealias GetBrightness = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightness = @convention(c) (UInt32, Float) -> Int32

    private struct Functions {
        let get: GetBrightness
        let set: SetBrightness
    }

    private static let functions: Functions? = {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        guard let handle = dlopen(path, RTLD_LAZY),
              let getSymbol = dlsym(handle, "DisplayServicesGetBrightness"),
              let setSymbol = dlsym(handle, "DisplayServicesSetBrightness")
        else { return nil }
        return Functions(
            get: unsafeBitCast(getSymbol, to: GetBrightness.self),
            set: unsafeBitCast(setSymbol, to: SetBrightness.self)
        )
    }()

    static func get(display: CGDirectDisplayID) -> Float? {
        guard let functions else { return nil }
        var value: Float = 0
        return functions.get(display, &value) == 0 ? value : nil
    }

    @discardableResult
    static func set(_ value: Float, display: CGDirectDisplayID) -> Bool {
        guard let functions else { return false }
        return functions.set(display, min(1, max(0, value))) == 0
    }
}

// MARK: - CPU & network sampling

private struct CPUSampler {
    private let host = mach_host_self()
    private var previous: (busy: UInt64, total: UInt64)?

    /// Fraction of CPU time spent busy since the previous call (0...1).
    mutating func sample() -> Double? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }

        let user = UInt64(info.cpu_ticks.0)
        let system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2)
        let nice = UInt64(info.cpu_ticks.3)
        let busy = user + system + nice
        let total = busy + idle
        defer { previous = (busy, total) }

        guard let previous, total > previous.total else { return nil }
        return Double(busy - previous.busy) / Double(total - previous.total)
    }
}

private struct NetworkSampler {
    private var previous: [String: (input: UInt32, output: UInt32)] = [:]
    private var previousDate: Date?

    /// Bytes per second received and sent on physical interfaces since the previous call.
    mutating func sample() -> (down: Double, up: Double)? {
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let first = addresses else { return nil }
        defer { freeifaddrs(addresses) }

        var current: [String: (input: UInt32, output: UInt32)] = [:]
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_LINK),
                  let data = entry.ifa_data
            else { continue }
            let name = String(cString: entry.ifa_name)
            // Physical Wi-Fi/Ethernet and cellular only; skips loopback, VPN tunnels and AWDL.
            guard name.hasPrefix("en") || name.hasPrefix("pdp_ip") else { continue }
            let stats = data.assumingMemoryBound(to: if_data.self).pointee
            current[name] = (stats.ifi_ibytes, stats.ifi_obytes)
        }

        let now = Date()
        defer {
            previous = current
            previousDate = now
        }
        guard let previousDate else { return nil }
        let elapsed = now.timeIntervalSince(previousDate)
        guard elapsed > 0 else { return nil }

        var down: UInt64 = 0
        var up: UInt64 = 0
        for (name, counters) in current {
            guard let old = previous[name] else { continue }
            // The 32-bit kernel counters wrap at 4 GiB; &- yields the true delta across a wrap.
            down += UInt64(counters.input &- old.input)
            up += UInt64(counters.output &- old.output)
        }
        return (Double(down) / elapsed, Double(up) / elapsed)
    }
}

// MARK: - Controller

/// Output volume, display brightness, and live CPU / network sparklines.
/// Sampling only runs while the System tab is on screen, so it costs nothing otherwise.
@MainActor
final class SystemControl: ObservableObject {
    static let historyLength = 40

    @Published private(set) var volume: Float = 0.5
    @Published private(set) var brightness: Float?
    @Published private(set) var cpuHistory: [Double] = []
    @Published private(set) var downHistory: [Double] = []
    @Published private(set) var upHistory: [Double] = []

    private var cpuSampler = CPUSampler()
    private var networkSampler = NetworkSampler()
    private var samplingTimer: Timer?

    var currentCPU: Double? { cpuHistory.last }
    var currentDown: Double? { downHistory.last }
    var currentUp: Double? { upHistory.last }

    func refreshLevels() {
        if let current = SystemVolume.get() {
            volume = current
        }
        brightness = Self.hostDisplay().flatMap { DisplayBrightness.get(display: $0) }
    }

    @discardableResult
    func adjustVolume(by delta: Float) -> Float {
        let base = SystemVolume.get() ?? volume
        setVolume(base + delta)
        return volume
    }

    func setVolume(_ value: Float) {
        let clamped = min(1, max(0, value))
        SystemVolume.set(clamped)
        volume = SystemVolume.get() ?? clamped
    }

    /// Returns the new brightness, or nil when the island's display has no controllable backlight.
    func adjustBrightness(by delta: Float) -> Float? {
        guard let display = Self.hostDisplay(),
              let current = DisplayBrightness.get(display: display)
        else {
            brightness = nil
            return nil
        }
        setBrightness(current + delta)
        return brightness
    }

    func setBrightness(_ value: Float) {
        guard let display = Self.hostDisplay() else { return }
        let clamped = min(1, max(0, value))
        DisplayBrightness.set(clamped, display: display)
        brightness = DisplayBrightness.get(display: display) ?? clamped
    }

    func setSampling(_ enabled: Bool) {
        if enabled {
            guard samplingTimer == nil else { return }
            refreshLevels()
            sample()
            let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.sample() }
            }
            RunLoop.main.add(timer, forMode: .common)
            samplingTimer = timer
        } else {
            samplingTimer?.invalidate()
            samplingTimer = nil
        }
    }

    private func sample() {
        if let cpu = cpuSampler.sample() {
            cpuHistory = Self.append(cpu, to: cpuHistory)
        }
        if let network = networkSampler.sample() {
            downHistory = Self.append(network.down, to: downHistory)
            upHistory = Self.append(network.up, to: upHistory)
        }
        if let current = SystemVolume.get(), abs(current - volume) > 0.005 {
            volume = current
        }
    }

    private static func append(_ value: Double, to history: [Double]) -> [Double] {
        var history = history
        history.append(value)
        if history.count > historyLength {
            history.removeFirst(history.count - historyLength)
        }
        return history
    }

    /// The display hosting the island: the notched built-in panel, else the main screen.
    private static func hostDisplay() -> CGDirectDisplayID? {
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main
        let number = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return number.map { CGDirectDisplayID($0.uint32Value) }
    }

    static func formatRate(_ bytesPerSecond: Double?) -> String {
        guard let bytesPerSecond else { return "—" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .binary
        formatter.allowedUnits = bytesPerSecond < 1024 * 1024 ? [.useKB] : [.useMB, .useGB]
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: Int64(bytesPerSecond)) + "/s"
    }
}

// MARK: - Level HUD (scroll feedback)

struct LevelHUD: Equatable {
    enum Kind: Equatable {
        case volume
        case brightness
        case scrub(seconds: Double)
    }

    var kind: Kind
    var value: Double

    var symbol: String {
        switch kind {
        case .volume:
            if value <= 0 { return "speaker.slash.fill" }
            return value < 0.34 ? "speaker.wave.1.fill" : value < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        case .brightness:
            return value < 0.5 ? "sun.min.fill" : "sun.max.fill"
        case .scrub(let seconds):
            return seconds >= 0 ? "goforward" : "gobackward"
        }
    }
}

// MARK: - Views

struct LevelBar: View {
    let value: Double
    var tint: Color = .white

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.2))
                Capsule().fill(tint).frame(width: proxy.size.width * min(1, max(0, value)))
            }
        }
        .frame(height: 5)
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: value)
    }
}

/// Draggable slider for volume or brightness.
struct LevelSlider: View {
    let symbol: String
    let value: Double
    let onChange: (Double) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 14)
            GeometryReader { proxy in
                let width = max(1, proxy.size.width)
                LevelBar(value: value)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0).onChanged { gesture in
                            onChange(min(1, max(0, gesture.location.x / width)))
                        }
                    )
            }
            .frame(height: 14)
        }
    }
}

struct Sparkline: View {
    let values: [Double]
    var minimumScale: Double = 0
    var tint: Color = .white

    var body: some View {
        GeometryReader { proxy in
            let maximum = max(values.max() ?? 0, minimumScale, .ulpOfOne)
            let step = proxy.size.width / CGFloat(max(1, SystemControl.historyLength - 1))
            let offset = CGFloat(SystemControl.historyLength - values.count) * step
            let points = values.enumerated().map { index, value in
                CGPoint(
                    x: offset + CGFloat(index) * step,
                    y: proxy.size.height * (1 - CGFloat(value / maximum))
                )
            }
            ZStack {
                if points.count > 1 {
                    Path { path in
                        path.move(to: CGPoint(x: points[0].x, y: proxy.size.height))
                        points.forEach { path.addLine(to: $0) }
                        path.addLine(to: CGPoint(x: points[points.count - 1].x, y: proxy.size.height))
                        path.closeSubpath()
                    }
                    .fill(tint.opacity(0.15))
                    Path { path in
                        path.move(to: points[0])
                        points.dropFirst().forEach { path.addLine(to: $0) }
                    }
                    .stroke(tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }
}

struct StatCard<Graph: View>: View {
    let title: String
    let value: String
    @ViewBuilder let graph: () -> Graph

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
                    .textCase(.uppercase)
                Spacer(minLength: 4)
                Text(value)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            graph()
                .frame(maxHeight: .infinity)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06)))
    }
}

struct SystemControlView: View {
    @ObservedObject var system: SystemControl
    @ObservedObject var privacy: PrivacyMonitor
    @ObservedObject var battery: BatteryMonitor

    var body: some View {
        VStack(spacing: 8) {
            PrivacyStatusRow(privacy: privacy)

            HStack(spacing: 14) {
                LevelSlider(
                    symbol: LevelHUD(kind: .volume, value: Double(system.volume)).symbol,
                    value: Double(system.volume)
                ) { system.setVolume(Float($0)) }
                if let brightness = system.brightness {
                    LevelSlider(symbol: "sun.max.fill", value: Double(brightness)) {
                        system.setBrightness(Float($0))
                    }
                }
            }

            HStack(spacing: 8) {
                StatCard(title: "CPU", value: system.currentCPU.map { "\(Int(($0 * 100).rounded()))%" } ?? "—") {
                    Sparkline(values: system.cpuHistory, minimumScale: 1)
                }
                StatCard(title: "Net", value: "↓ " + SystemControl.formatRate(system.currentDown)) {
                    ZStack {
                        Sparkline(values: system.upHistory, minimumScale: 64 * 1024, tint: .white.opacity(0.45))
                        Sparkline(values: system.downHistory, minimumScale: 64 * 1024)
                    }
                }
                BatteryCard(status: battery.status)
                    .frame(width: 70)
            }
        }
    }
}

private struct BatteryCard: View {
    let status: BatteryStatus

    var body: some View {
        VStack(spacing: 4) {
            BatterySymbol(status: status)
            Text(status.hasBattery ? "\(status.percentage)%" : "AC")
                .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
            Text(status.statusText)
                .font(.system(size: 8, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06)))
    }
}
