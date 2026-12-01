import AppKit
import SwiftUI

// MARK: - Model

enum MediaSource: String, CaseIterable, Sendable {
    case music = "Music"
    case spotify = "Spotify"

    var bundleIdentifier: String {
        switch self {
        case .music: return "com.apple.Music"
        case .spotify: return "com.spotify.client"
        }
    }

    var accent: Color {
        switch self {
        case .music: return Color(red: 0.98, green: 0.24, blue: 0.35)
        case .spotify: return Color(red: 0.12, green: 0.84, blue: 0.38)
        }
    }
}

struct NowPlaying: Equatable, Sendable {
    var source: MediaSource
    var trackID: String
    var title: String
    var artist: String
    var album: String
    var isPlaying: Bool
    var duration: Double
    var position: Double
    var artworkURL: String?
    var fetchedAt: Date

    /// Position interpolated from the last poll so the progress bar moves smoothly.
    func elapsed(at date: Date) -> Double {
        guard isPlaying else { return position }
        let value = position + date.timeIntervalSince(fetchedAt)
        return duration > 0 ? min(duration, value) : value
    }

    var artworkKey: String { "\(source.rawValue):\(trackID)" }
}

// MARK: - AppleScript bridge

/// All AppleScript runs on one serial queue (NSAppleScript is not thread-safe).
enum MediaScripting {
    static func run(_ source: String) -> NSAppleEventDescriptor? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        return error == nil ? result : nil
    }

    static func fetch(_ source: MediaSource) -> NowPlaying? {
        let script: String
        switch source {
        case .music:
            script = """
            if application "Music" is running then
                tell application "Music"
                    try
                        if player state is stopped then return {"stopped"}
                        set t to current track
                        return {(player state as text), (name of t), (artist of t), (album of t), (duration of t), (player position), (persistent ID of t), ""}
                    on error
                        return {"stopped"}
                    end try
                end tell
            end if
            return {"stopped"}
            """
        case .spotify:
            script = """
            if application "Spotify" is running then
                tell application "Spotify"
                    try
                        if player state is stopped then return {"stopped"}
                        set t to current track
                        return {(player state as text), (name of t), (artist of t), (album of t), ((duration of t) / 1000), (player position), (id of t), (artwork url of t)}
                    on error
                        return {"stopped"}
                    end try
                end tell
            end if
            return {"stopped"}
            """
        }

        guard let list = run(script), list.numberOfItems >= 8 else { return nil }
        let state = list.atIndex(1)?.stringValue ?? "stopped"
        guard state != "stopped" else { return nil }

        let artwork = list.atIndex(8)?.stringValue ?? ""
        return NowPlaying(
            source: source,
            trackID: list.atIndex(7)?.stringValue ?? "",
            title: list.atIndex(2)?.stringValue ?? "Unknown Title",
            artist: list.atIndex(3)?.stringValue ?? "",
            album: list.atIndex(4)?.stringValue ?? "",
            isPlaying: state == "playing",
            duration: list.atIndex(5)?.doubleValue ?? 0,
            position: list.atIndex(6)?.doubleValue ?? 0,
            artworkURL: artwork.isEmpty ? nil : artwork,
            fetchedAt: Date()
        )
    }

    static func musicArtworkData() -> Data? {
        let script = """
        if application "Music" is running then
            tell application "Music"
                try
                    return raw data of artwork 1 of current track
                end try
            end tell
        end if
        return ""
        """
        guard let descriptor = run(script), descriptor.stringValue?.isEmpty != true else { return nil }
        let data = descriptor.data
        return data.isEmpty ? nil : data
    }
}

// MARK: - Controller

/// Polls Apple Music / Spotify once per second (only while they are running, so the
/// app is never launched by Bezel) and refreshes instantly on their player notifications.
@MainActor
final class MediaController: ObservableObject {
    @Published private(set) var track: NowPlaying?
    @Published private(set) var artwork: NSImage?

    private let scriptQueue = DispatchQueue(label: "app.bezel.applescript", qos: .userInitiated)
    private var pollTimer: Timer?
    private var isFetching = false
    private var artworkKey: String?
    private var observers: [NSObjectProtocol] = []

    func start() {
        guard pollTimer == nil else { return }

        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer

        let distributed = DistributedNotificationCenter.default()
        for name in ["com.apple.Music.playerInfo", "com.spotify.client.PlaybackStateChanged"] {
            let token = distributed.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            observers.append(token)
        }

        let workspace = NSWorkspace.shared.notificationCenter
        let token = workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        observers.append(token)

        refresh()
    }

    func refresh() {
        guard !isFetching else { return }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let sources = MediaSource.allCases.filter { running.contains($0.bundleIdentifier) }
        guard !sources.isEmpty else {
            apply(nil)
            return
        }

        isFetching = true
        scriptQueue.async { [weak self] in
            let results = sources.compactMap { MediaScripting.fetch($0) }
            Task { @MainActor in
                guard let self else { return }
                self.isFetching = false
                self.apply(self.choose(from: results))
            }
        }
    }

    // MARK: Commands

    func togglePlayPause() {
        guard var current = track else { return }
        let now = Date()
        current.position = current.elapsed(at: now)
        current.fetchedAt = now
        current.isPlaying.toggle()
        track = current
        send("playpause")
    }

    func nextTrack() {
        send("next track")
    }

    func previousTrack() {
        send("previous track")
    }

    func seek(toFraction fraction: Double) {
        guard var current = track, current.duration > 0 else { return }
        let target = max(0, min(1, fraction)) * current.duration
        current.position = target
        current.fetchedAt = Date()
        track = current
        send("set player position to \(String(format: "%.2f", target))")
    }

    func openPlayer(_ source: MediaSource) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleIdentifier) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func isInstalled(_ source: MediaSource) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleIdentifier) != nil
    }

    // MARK: Private

    private func send(_ command: String) {
        guard let source = track?.source else { return }
        let script = "tell application \"\(source.rawValue)\" to \(command)"
        scriptQueue.async { [weak self] in
            _ = MediaScripting.run(script)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                self?.refresh()
            }
        }
    }

    private func choose(from results: [NowPlaying]) -> NowPlaying? {
        if let playing = results.first(where: \.isPlaying) { return playing }
        if let previous = track?.source, let same = results.first(where: { $0.source == previous }) { return same }
        return results.first
    }

    private func apply(_ newTrack: NowPlaying?) {
        if track != newTrack {
            track = newTrack
        }
        guard let newTrack else {
            artworkKey = nil
            artwork = nil
            return
        }
        guard newTrack.artworkKey != artworkKey else { return }
        artworkKey = newTrack.artworkKey
        artwork = nil
        loadArtwork(for: newTrack)
    }

    private func loadArtwork(for track: NowPlaying) {
        let key = track.artworkKey
        switch track.source {
        case .music:
            scriptQueue.async { [weak self] in
                let data = MediaScripting.musicArtworkData()
                Task { @MainActor in
                    guard let self, self.artworkKey == key, let data else { return }
                    self.artwork = NSImage(data: data)
                }
            }
        case .spotify:
            guard let string = track.artworkURL, let url = URL(string: string) else { return }
            Task { [weak self] in
                guard let (data, _) = try? await URLSession.shared.data(from: url) else { return }
                guard let self, self.artworkKey == key else { return }
                self.artwork = NSImage(data: data)
            }
        }
    }
}

// MARK: - Views

struct ArtworkView: View {
    let image: NSImage?
    let size: CGFloat
    let cornerRadius: CGFloat
    var accent: Color = .gray

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                accent.opacity(0.35)
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Animated equalizer; bars settle to a low resting height while paused.
struct EqualizerBars: View {
    let isPlaying: Bool
    var color: Color = .white
    var barCount: Int = 4
    var maxHeight: CGFloat = 16

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<barCount, id: \.self) { index in
                    Capsule()
                        .fill(color)
                        .frame(width: 3, height: max(3, maxHeight * level(index: index, time: time)))
                }
            }
            .frame(height: maxHeight)
            .animation(.easeOut(duration: 0.2), value: isPlaying)
        }
    }

    private func level(index: Int, time: TimeInterval) -> CGFloat {
        guard isPlaying else { return 0.2 }
        let phase = Double(index) * 1.7
        let speed = 5.0 + Double(index) * 1.3
        let value = abs(sin(time * speed + phase) * cos(time * 1.3 + phase * 0.5))
        return CGFloat(0.3 + 0.7 * value)
    }
}

/// Interactive progress bar: drag or click anywhere to seek.
struct ScrubberBar: View {
    let progress: Double
    var tint: Color = .white
    let onSeek: (Double) -> Void

    // Declared as explicit `State` storage instead of `@State`: newer SDKs implement
    // `@State` as a macro whose plugin ships only with Xcode, so this keeps the package
    // buildable with the Command Line Tools as well.
    private let dragState = State<Double?>(initialValue: nil)

    private var dragProgress: Double? {
        get { dragState.wrappedValue }
        nonmutating set { dragState.wrappedValue = newValue }
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let value = min(1, max(0, dragProgress ?? progress))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
                Capsule().fill(tint).frame(width: width * value)
            }
            .frame(height: dragProgress == nil ? 4 : 6)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        dragProgress = min(1, max(0, gesture.location.x / width))
                    }
                    .onEnded { gesture in
                        let final = min(1, max(0, gesture.location.x / width))
                        onSeek(final)
                        dragProgress = nil
                    }
            )
            .animation(.easeOut(duration: 0.15), value: dragProgress == nil)
        }
        .frame(height: 12)
    }
}

struct MediaPlayerView: View {
    @ObservedObject var media: MediaController

    var body: some View {
        if let track = media.track {
            HStack(spacing: 14) {
                ArtworkView(image: media.artwork, size: 88, cornerRadius: 12, accent: track.source.accent)
                    .shadow(color: track.source.accent.opacity(0.35), radius: 10)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(.system(size: 14, weight: .semibold))
                                .lineLimit(1)
                            Text(track.artist.isEmpty ? track.album : track.artist)
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.6))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        EqualizerBars(isPlaying: track.isPlaying, color: track.source.accent)
                    }

                    TimelineView(.periodic(from: .now, by: 0.5)) { context in
                        let elapsed = track.elapsed(at: context.date)
                        VStack(spacing: 2) {
                            ScrubberBar(
                                progress: track.duration > 0 ? elapsed / track.duration : 0,
                                tint: .white
                            ) { fraction in
                                media.seek(toFraction: fraction)
                            }
                            HStack {
                                Text(Self.format(elapsed))
                                Spacer()
                                Text("-" + Self.format(max(0, track.duration - elapsed)))
                            }
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.5))
                        }
                    }

                    HStack(spacing: 26) {
                        Spacer()
                        TransportButton(symbol: "backward.fill", size: 14) { media.previousTrack() }
                        TransportButton(symbol: track.isPlaying ? "pause.fill" : "play.fill", size: 20) {
                            media.togglePlayPause()
                        }
                        TransportButton(symbol: "forward.fill", size: 14) { media.nextTrack() }
                        Spacer()
                    }
                }
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "music.note.list")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                Text("Nothing playing")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                HStack(spacing: 8) {
                    ForEach(MediaSource.allCases.filter { media.isInstalled($0) }, id: \.self) { source in
                        Button("Open \(source.rawValue)") { media.openPlayer(source) }
                            .buttonStyle(ChipButtonStyle(tint: source.accent))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct TransportButton: View {
    let symbol: String
    let size: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: 30, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
    }
}

struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.85 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct ChipButtonStyle: ButtonStyle {
    var tint: Color = .white
    var isSelected: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(isSelected ? Color.black : Color.white)
            .background(
                Capsule().fill(isSelected ? tint : tint.opacity(configuration.isPressed ? 0.35 : 0.2))
            )
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
    }
}
