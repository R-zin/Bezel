import SwiftUI

/// Notch silhouette: small outward-curving "ears" at the top corners so the island
/// melts into the bezel, and smooth rounded bottom corners. Both radii animate.
struct RoundedCornerShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set {
            topRadius = newValue.first
            bottomRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let top = max(0, min(topRadius, rect.width / 4))
        let bottom = max(0, min(bottomRadius, (rect.width - 2 * top) / 2, rect.height / 2))

        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))

        // Top-left ear (curves inward toward the body).
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + top, y: rect.minY + top),
            control: CGPoint(x: rect.minX + top, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.minX + top, y: rect.maxY - bottom))

        // Bottom-left corner (cubic for a continuous, squircle-like curve).
        path.addCurve(
            to: CGPoint(x: rect.minX + top + bottom, y: rect.maxY),
            control1: CGPoint(x: rect.minX + top, y: rect.maxY - bottom * 0.45),
            control2: CGPoint(x: rect.minX + top + bottom * 0.45, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - top - bottom, y: rect.maxY))

        // Bottom-right corner.
        path.addCurve(
            to: CGPoint(x: rect.maxX - top, y: rect.maxY - bottom),
            control1: CGPoint(x: rect.maxX - top - bottom * 0.45, y: rect.maxY),
            control2: CGPoint(x: rect.maxX - top, y: rect.maxY - bottom * 0.45)
        )
        path.addLine(to: CGPoint(x: rect.maxX - top, y: rect.minY + top))

        // Top-right ear.
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - top, y: rect.minY)
        )
        path.closeSubpath()
        return path
    }
}

/// Root SwiftUI view placed in the fixed-size panel; the island is pinned top-center.
struct NotchContainerView: View {
    @ObservedObject var viewModel: NotchViewModel

    var body: some View {
        let geometry = viewModel.geometry
        let state = viewModel.state
        let radii = geometry.cornerRadii(for: state)
        let size = geometry.frameSize(for: state)
        let shape = RoundedCornerShape(topRadius: radii.top, bottomRadius: radii.bottom)

        ZStack(alignment: .top) {
            shape
                .fill(Color.black)
                .onTapGesture { location in
                    switch viewModel.state {
                    case .peek: viewModel.expandFromPeek(trailing: location.x > size.width / 2)
                    case .idle: viewModel.expand()
                    case .expanded: break
                    }
                }

            IslandContent(viewModel: viewModel)
                .padding(.horizontal, radii.top)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .contentShape(shape)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
    }
}

private struct IslandContent: View {
    @ObservedObject var viewModel: NotchViewModel

    var body: some View {
        ZStack(alignment: .top) {
            switch viewModel.state {
            case .idle:
                Color.clear
                    .allowsHitTesting(false)
            case .peek:
                PeekView(
                    viewModel: viewModel,
                    media: viewModel.media,
                    battery: viewModel.battery,
                    focus: viewModel.focus,
                    privacy: viewModel.privacy,
                    calendar: viewModel.calendar,
                    github: viewModel.github
                )
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
            case .expanded:
                ExpandedView(viewModel: viewModel, github: viewModel.github)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
            }
        }
    }
}

// MARK: - Peek (compact live activity)

/// Wings beside the hardware notch. Priority, highest first: scroll level HUD, pill
/// notification, imminent meeting, music, focus timer, mic/camera activity, battery.
/// Everything ignores clicks (so a click expands the island) except the privacy indicator,
/// which toggles the microphone mute.
private struct PeekView: View {
    @ObservedObject var viewModel: NotchViewModel
    @ObservedObject var media: MediaController
    @ObservedObject var battery: BatteryMonitor
    @ObservedObject var focus: FocusTimer
    @ObservedObject var privacy: PrivacyMonitor
    @ObservedObject var calendar: CalendarMonitor
    @ObservedObject var github: GitHubMonitor

    var body: some View {
        let geometry = viewModel.geometry
        HStack(spacing: 0) {
            leading
                .frame(width: NotchGeometry.peekWingWidth)
                .allowsHitTesting(false)
            Color.clear
                .frame(width: geometry.notchSize.width)
            HStack(spacing: 4) {
                if viewModel.levelHUD == nil {
                    PrivacyIndicator(privacy: privacy)
                }
                trailing
                    .allowsHitTesting(false)
            }
            .frame(width: NotchGeometry.peekWingWidth)
        }
        .frame(height: geometry.notchSize.height)
        .animation(NotchViewModel.spring, value: privacy.isActive)
    }

    private var artSize: CGFloat {
        max(14, viewModel.geometry.notchSize.height - 12)
    }

    @ViewBuilder
    private var leading: some View {
        if let hud = viewModel.levelHUD {
            Image(systemName: hud.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
        } else if let pill = viewModel.pill {
            switch pill {
            case .charging:
                Image(systemName: "bolt.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.green)
            case .phaseComplete(let finished):
                Image(systemName: finished.next.symbol)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(finished.next.tint)
            case .github(_, let isFailure):
                HStack(spacing: 6) {
                    Image(systemName: NotchTab.github.symbol)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(isFailure ? Color.red : Color.white)
                    if let latest = github.latestCI {
                        GitHubChecksRing(counts: latest.counts)
                    }
                }
            }
        } else if let meeting = calendar.imminentMeeting {
            Image(systemName: meeting.joinURL != nil ? "video.fill" : "calendar")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
        } else if let track = media.track {
            ArtworkView(image: media.artwork, size: artSize, cornerRadius: 5, accent: track.source.accent)
        } else if focus.isActive {
            Image(systemName: focus.phase.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(focus.phase.tint)
        } else if privacy.isActive {
            Image(systemName: privacy.isCameraInUse ? "video.fill" : (privacy.isMicMuted ? "mic.slash.fill" : "mic.fill"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(privacy.isCameraInUse ? Color.green : Color.orange)
        } else {
            BatterySymbol(status: battery.status)
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if let hud = viewModel.levelHUD {
            LevelBar(value: hud.value)
                .frame(width: 46)
        } else if let pill = viewModel.pill {
            switch pill {
            case .charging(let percentage):
                Text("\(percentage)%")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.green)
            case .phaseComplete(let finished):
                Text(finished.next.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(finished.next.tint)
            case .github(let text, let isFailure):
                Text(text)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isFailure ? Color.red : Color.white)
                    .lineLimit(1)
            }
        } else if let meeting = calendar.imminentMeeting {
            TimelineView(.periodic(from: .now, by: 15)) { context in
                Text(meeting.shortCountdown(at: context.date))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(meeting.isOngoing(at: context.date) ? Color.red : Color.white)
            }
        } else if focus.isActive {
            HStack(spacing: 4) {
                FocusRing(progress: focus.progress, tint: focus.phase.tint, lineWidth: 2.5)
                    .frame(width: 13, height: 13)
                Text(FocusTimer.format(focus.remaining))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(focus.phase.tint)
            }
        } else if let track = media.track {
            EqualizerBars(isPlaying: track.isPlaying, color: track.source.accent, maxHeight: 14)
        } else if privacy.isActive {
            EmptyView()
        } else if battery.status.hasBattery {
            Text("\(battery.status.percentage)%")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.85))
        } else {
            Text(Date.now, format: .dateTime.hour().minute())
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.85))
        }
    }
}

// MARK: - Expanded

private struct ExpandedView: View {
    @ObservedObject var viewModel: NotchViewModel
    @ObservedObject var github: GitHubMonitor

    var body: some View {
        let geometry = viewModel.geometry
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                TabSwitcher(tabs: NotchTab.leadingTabs, selection: $viewModel.selectedTab)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 10)
                Color.clear
                    .frame(width: geometry.notchSize.width)
                TabSwitcher(
                    tabs: trailingTabs,
                    selection: $viewModel.selectedTab,
                    tabWidth: trailingTabWidth,
                    badged: github.items.isEmpty ? [] : [.github]
                )
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 10)
            }
            .frame(height: geometry.notchSize.height)

            ZStack {
                switch viewModel.selectedTab {
                case .media:
                    MediaPlayerView(media: viewModel.media)
                        .transition(.opacity)
                case .shelf:
                    FileShelfView(shelf: viewModel.shelf, viewModel: viewModel)
                        .transition(.opacity)
                case .clipboard:
                    ClipboardView(clipboard: viewModel.clipboard) { message in
                        viewModel.showToast(message)
                    }
                    .transition(.opacity)
                case .calendar:
                    CalendarView(calendar: viewModel.calendar)
                        .transition(.opacity)
                case .system:
                    SystemControlView(system: viewModel.system, privacy: viewModel.privacy, battery: viewModel.battery)
                        .transition(.opacity)
                case .focus:
                    FocusTimerView(focus: viewModel.focus)
                        .transition(.opacity)
                case .github:
                    GitHubView(github: github) { viewModel.openSettings() }
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 14)
        }
        .foregroundStyle(.white)
        .overlay(alignment: .bottom) {
            Group {
                if let toast = viewModel.toast {
                    ToastView(text: toast)
                } else if let hud = viewModel.levelHUD {
                    HStack(spacing: 8) {
                        Image(systemName: hud.symbol)
                            .font(.system(size: 11, weight: .semibold))
                        LevelBar(value: hud.value)
                            .frame(width: 120)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Color(white: 0.12)))
                }
            }
            .padding(.bottom, 10)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var trailingTabs: [NotchTab] {
        NotchTab.trailingTabs.filter { $0 != .github || github.showInNotch }
    }

    /// Four tabs are wider than the space beside the notch, so they share what there is.
    private var trailingTabWidth: CGFloat {
        guard trailingTabs.count > 3 else { return TabSwitcher.defaultTabWidth }
        let geometry = viewModel.geometry
        let wing = (geometry.bodySize(for: .expanded).width - geometry.notchSize.width) / 2 - 10
        let count = CGFloat(trailingTabs.count)
        return min(TabSwitcher.defaultTabWidth, (wing - TabSwitcher.spacing * (count - 1)) / count)
    }
}

private struct ToastView: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11, weight: .bold))
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(.black)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Capsule().fill(Color.white))
        .shadow(color: .black.opacity(0.5), radius: 8, y: 2)
    }
}

private struct TabSwitcher: View {
    static let defaultTabWidth: CGFloat = 24
    static let spacing: CGFloat = 2

    let tabs: [NotchTab]
    @Binding var selection: NotchTab
    var tabWidth: CGFloat = Self.defaultTabWidth
    /// Tabs with something unread.
    var badged: Set<NotchTab> = []

    var body: some View {
        HStack(spacing: Self.spacing) {
            ForEach(tabs) { tab in
                Button {
                    withAnimation(NotchViewModel.spring) { selection = tab }
                } label: {
                    Image(systemName: tab.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(selection == tab ? Color.white : Color.white.opacity(0.45))
                        .frame(width: tabWidth, height: 20)
                        .background(
                            Capsule().fill(Color.white.opacity(selection == tab ? 0.16 : 0))
                        )
                        .overlay(alignment: .topTrailing) {
                            if badged.contains(tab) {
                                Circle()
                                    .fill(Color.blue)
                                    .frame(width: 5, height: 5)
                                    .accessibilityLabel("Unread")
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(tab.title)
            }
        }
    }
}
