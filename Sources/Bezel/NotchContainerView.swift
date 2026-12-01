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
                .onTapGesture {
                    if viewModel.state != .expanded {
                        viewModel.expand()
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
                    timer: viewModel.timer
                )
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
            case .expanded:
                ExpandedView(viewModel: viewModel)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
            }
        }
    }
}

// MARK: - Peek (compact live activity)

private struct PeekView: View {
    @ObservedObject var viewModel: NotchViewModel
    @ObservedObject var media: MediaController
    @ObservedObject var battery: BatteryMonitor
    @ObservedObject var timer: CountdownTimer

    var body: some View {
        let geometry = viewModel.geometry
        HStack(spacing: 0) {
            leading
                .frame(width: NotchGeometry.peekWingWidth)
            Color.clear
                .frame(width: geometry.notchSize.width)
            trailing
                .frame(width: NotchGeometry.peekWingWidth)
        }
        .frame(height: geometry.notchSize.height)
    }

    private var artSize: CGFloat {
        max(14, viewModel.geometry.notchSize.height - 12)
    }

    @ViewBuilder
    private var leading: some View {
        if let pill = viewModel.pill {
            switch pill {
            case .charging:
                Image(systemName: "bolt.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.green)
            case .timerDone:
                Image(systemName: "timer")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.orange)
            }
        } else if let track = media.track {
            ArtworkView(image: media.artwork, size: artSize, cornerRadius: 5, accent: track.source.accent)
        } else if timer.isRunning {
            Image(systemName: "timer")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.orange)
        } else {
            BatterySymbol(status: battery.status)
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if let pill = viewModel.pill {
            switch pill {
            case .charging(let percentage):
                Text("\(percentage)%")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.green)
            case .timerDone:
                Text("Done")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)
            }
        } else if let track = media.track {
            EqualizerBars(isPlaying: track.isPlaying, color: track.source.accent, maxHeight: 14)
        } else if timer.isRunning {
            Text(CountdownTimer.format(timer.remaining))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.orange)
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

    var body: some View {
        let geometry = viewModel.geometry
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                TabSwitcher(selection: $viewModel.selectedTab)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 10)
                Color.clear
                    .frame(width: geometry.notchSize.width)
                HeaderStatus(battery: viewModel.battery, selectedTab: viewModel.selectedTab)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 12)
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
                case .hud:
                    SystemHUDView(battery: viewModel.battery, timer: viewModel.timer)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 14)
        }
        .foregroundStyle(.white)
    }
}

private struct TabSwitcher: View {
    @Binding var selection: NotchTab

    var body: some View {
        HStack(spacing: 2) {
            ForEach(NotchTab.allCases) { tab in
                Button {
                    withAnimation(NotchViewModel.spring) { selection = tab }
                } label: {
                    Image(systemName: tab.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(selection == tab ? Color.white : Color.white.opacity(0.45))
                        .frame(width: 24, height: 20)
                        .background(
                            Capsule().fill(Color.white.opacity(selection == tab ? 0.16 : 0))
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(tab.title)
            }
        }
    }
}

private struct HeaderStatus: View {
    @ObservedObject var battery: BatteryMonitor
    let selectedTab: NotchTab

    var body: some View {
        if battery.status.hasBattery {
            HStack(spacing: 4) {
                Text("\(battery.status.percentage)%")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
                BatterySymbol(status: battery.status)
            }
        } else {
            Text(selectedTab.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
        }
    }
}
