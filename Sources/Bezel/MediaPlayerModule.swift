import AppKit
import ScriptingBridge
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

// MARK: - ScriptingBridge

enum MediaCommand: Sendable {
    case playPause
    case nextTrack
    case previousTrack
    case seek(Double)
}

/// Talks to Music and Spotify through ScriptingBridge, which sends Apple Events directly.
/// Unlike `NSAppleScript`, nothing is compiled per call, so macOS doesn't run its
/// XProtect script scan (and keep its ~13 MB rule set resident) once a second.
/// Every method must be called on `MediaController`'s serial queue.
enum MediaScripting {
    /// Four-char codes shared by Music's and Spotify's `player state` enums.
    private static let playingState: UInt32 = 0x6B50_5350 // 'kPSP'
    private static let stoppedState: UInt32 = 0x6B50_5353 // 'kPSS'

    nonisolated(unsafe) private static var applications: [MediaSource: SBApplication] = [:]

    private static func application(for source: MediaSource) -> SBApplication? {
        if let cached = applications[source] { return cached }
        guard let app = SBApplication(bundleIdentifier: source.bundleIdentifier) else { return nil }
        applications[source] = app
        return app
    }

    /// Reads a scripting property only if the generated class has it, so an unexpected
    /// scripting dictionary can never raise `NSUnknownKeyException`.
    private static func property(_ key: String, of object: NSObject?) -> Any? {
        guard let object, object.responds(to: NSSelectorFromString(key)) else { return nil }
        return object.value(forKey: key)
    }

    private static func string(_ key: String, of object: NSObject?) -> String? {
        property(key, of: object) as? String
    }

    private static func number(_ key: String, of object: NSObject?) -> Double? {
        (property(key, of: object) as? NSNumber)?.doubleValue
    }

    static func fetch(_ source: MediaSource) -> NowPlaying? {
        guard let app = application(for: source), app.isRunning else { return nil }

        let state = (property("playerState", of: app) as? NSNumber)?.uint32Value ?? stoppedState
        guard state != stoppedState,
              let track = property("currentTrack", of: app) as? SBObject
        else { return nil }

        // `currentTrack` is a lazy object specifier; only the property reads below send
        // Apple Events. Each one is a round trip to the player, so a steady-state poll
        // reads just three: player state, track ID and position.
        let idKey = source == .music ? "persistentID" : "id"
        // An empty track (nothing loaded) has no identifier; treat it as stopped.
        guard let trackID = string(idKey, of: track), !trackID.isEmpty else { return nil }

        let metadata = metadata(for: source, trackID: trackID, track: track)
        return NowPlaying(
            source: source,
            trackID: trackID,
            title: metadata.title,
            artist: metadata.artist,
            album: metadata.album,
            isPlaying: state == playingState,
            duration: metadata.duration,
            position: number("playerPosition", of: app) ?? 0,
            artworkURL: metadata.artworkURL,
            fetchedAt: Date()
        )
    }

    /// Track fields that only change with the track, read once per track ID.
    private struct TrackMetadata {
        var trackID: String
        var title: String
        var artist: String
        var album: String
        var duration: Double
        var artworkURL: String?
    }

    nonisolated(unsafe) private static var metadataCache: [MediaSource: TrackMetadata] = [:]

    private static func metadata(for source: MediaSource, trackID: String, track: SBObject) -> TrackMetadata {
        if let cached = metadataCache[source], cached.trackID == trackID {
            return cached
        }

        var duration = number("duration", of: track) ?? 0
        var artworkURL: String?
        if source == .spotify {
            duration /= 1000 // Spotify reports milliseconds.
            artworkURL = string("artworkUrl", of: track)
        }

        let metadata = TrackMetadata(
            trackID: trackID,
            title: string("name", of: track) ?? "Unknown Title",
            artist: string("artist", of: track) ?? "",
            album: string("album", of: track) ?? "",
            duration: duration,
            artworkURL: artworkURL?.isEmpty == false ? artworkURL : nil
        )
        metadataCache[source] = metadata
        return metadata
    }

    static func perform(_ command: MediaCommand, on source: MediaSource) {
        guard let app = application(for: source), app.isRunning else { return }
        switch command {
        case .playPause:
            invoke("playpause", on: app)
        case .nextTrack:
            invoke("nextTrack", on: app)
        case .previousTrack:
            invoke("previousTrack", on: app)
        case .seek(let seconds):
            if app.responds(to: NSSelectorFromString("setPlayerPosition:")) {
                app.setValue(seconds, forKey: "playerPosition")
            }
        }
    }

    private static func invoke(_ selectorName: String, on app: SBApplication) {
        let selector = NSSelectorFromString(selectorName)
        if app.responds(to: selector) {
            _ = app.perform(selector)
        }
    }

    static func musicArtworkData() -> Data? {
        guard let app = application(for: .music), app.isRunning,
              let track = property("currentTrack", of: app) as? SBObject,
              let artworks = property("artworks", of: track) as? SBElementArray,
              artworks.count > 0,
              let artwork = artworks.object(at: 0) as? SBObject
        else { return nil }

        if let data = property("rawData", of: artwork) as? Data, !data.isEmpty {
            return data
        }
        if let image = property("data", of: artwork) as? NSImage {
            return image.tiffRepresentation
        }
        return nil
    }
}

// MARK: - Controller

/// Refreshes instantly on Apple Music / Spotify player notifications (play, pause, track
/// change) and polls every few seconds as a fallback, only while a player is running so
/// Bezel never launches one. Each ScriptingBridge read is an Apple Event round trip, so a
/// slow fallback poll keeps idle CPU low; the progress bar interpolates between polls.
@MainActor
final class MediaController: ObservableObject {
    @Published private(set) var track: NowPlaying?
    @Published private(set) var artwork: NSImage?

    private static let pollInterval: TimeInterval = 5

    private let scriptQueue = DispatchQueue(label: "app.bezel.scripting-bridge", qos: .userInitiated)
    private var pollTimer: Timer?
    private var isFetching = false
    private var artworkKey: String?
    private var pendingSeekTarget: Double?
    private var nudgeTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    func start() {
        guard pollTimer == nil else { return }

        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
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
        send(.playPause)
    }

    func nextTrack() {
        send(.nextTrack)
    }

    func previousTrack() {
        send(.previousTrack)
    }

    func seek(toFraction fraction: Double) {
        guard var current = track, current.duration > 0 else { return }
        let target = max(0, min(1, fraction)) * current.duration
        current.position = target
        current.fetchedAt = Date()
        track = current
        send(.seek(target))
    }

    /// Relative seek for ⌥-scroll scrubbing. Updates the UI immediately and coalesces bursts
    /// of scroll events into one Apple Event every 150 ms. Returns the new progress (0...1).
    @discardableResult
    func nudge(bySeconds seconds: Double) -> Double? {
        guard var current = track, current.duration > 0 else { return nil }
        let now = Date()
        let target = max(0, min(current.duration, current.elapsed(at: now) + seconds))
        current.position = target
        current.fetchedAt = now
        track = current
        pendingSeekTarget = target

        if nudgeTask == nil {
            nudgeTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard let self else { return }
                self.nudgeTask = nil
                if let pending = self.pendingSeekTarget {
                    self.pendingSeekTarget = nil
                    self.send(.seek(pending))
                }
            }
        }
        return target / current.duration
    }

    func openPlayer(_ source: MediaSource) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleIdentifier) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func isInstalled(_ source: MediaSource) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleIdentifier) != nil
    }

    // MARK: Private

    private func send(_ command: MediaCommand) {
        guard let source = track?.source else { return }
        scriptQueue.async { [weak self] in
            MediaScripting.perform(command, on: source)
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
