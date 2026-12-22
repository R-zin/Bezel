import AppKit
import EventKit
import SwiftUI

// MARK: - Model

struct UpcomingMeeting: Identifiable, Equatable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let joinURL: URL?
    let service: String?
    let calendarColor: NSColor?

    static func == (lhs: UpcomingMeeting, rhs: UpcomingMeeting) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.start == rhs.start
            && lhs.end == rhs.end && lhs.joinURL == rhs.joinURL
    }

    func isOngoing(at date: Date) -> Bool { start <= date && end > date }

    /// "in 4m", "in <1m", "now", "started 3m ago".
    func countdown(at date: Date) -> String {
        let seconds = start.timeIntervalSince(date)
        if seconds > 60 {
            let minutes = Int((seconds / 60).rounded(.up))
            return minutes >= 60 ? "in 1h" : "in \(minutes)m"
        }
        if seconds > 0 { return "in <1m" }
        let elapsed = Int(-seconds / 60)
        return elapsed < 1 ? "now" : "started \(elapsed)m ago"
    }

    /// Short form for the peek wing: "4m" or "Now".
    func shortCountdown(at date: Date) -> String {
        let seconds = start.timeIntervalSince(date)
        return seconds > 60 ? "\(Int((seconds / 60).rounded(.up)))m" : "Now"
    }
}

/// Finds Zoom, Google Meet, Microsoft Teams and Webex links in an event's fields.
enum MeetingLinkParser {
    private static let pattern = try? NSRegularExpression(
        pattern: #"https?://(?:[a-z0-9-]+\.)*(?:zoom\.us|zoomgov\.com|meet\.google\.com|teams\.microsoft\.com|teams\.live\.com|webex\.com)(?:/[^\s<>"'\)\]]*)?"#,
        options: [.caseInsensitive]
    )

    static func link(in event: EKEvent) -> (url: URL, service: String)? {
        let candidates = [event.url?.absoluteString, event.location, event.notes].compactMap { $0 }
        for text in candidates {
            if let match = firstLink(in: text) {
                return match
            }
        }
        return nil
    }

    static func firstLink(in text: String) -> (url: URL, service: String)? {
        guard let pattern else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = pattern.firstMatch(in: text, range: range),
              let swiftRange = Range(match.range, in: text)
        else { return nil }
        let trimmed = String(text[swiftRange]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;"))
        guard let url = URL(string: trimmed), let host = url.host?.lowercased() else { return nil }
        return (url, service(for: host))
    }

    private static func service(for host: String) -> String {
        if host.contains("zoom") { return "Zoom" }
        if host.contains("meet.google") { return "Google Meet" }
        if host.contains("teams") { return "Teams" }
        if host.contains("webex") { return "Webex" }
        return "Meeting"
    }
}

// MARK: - Monitor

/// Upcoming events from EventKit within the next hour, with meeting links extracted.
/// Never prompts on its own: access is requested only when the user taps "Allow".
@MainActor
final class CalendarMonitor: ObservableObject {
    enum Access: Equatable {
        case notDetermined
        case granted
        case denied
    }

    static let lookahead: TimeInterval = 60 * 60
    /// How long after a meeting starts it still counts as "joinable".
    static let lateJoinWindow: TimeInterval = 10 * 60
    /// How early the peek pill starts announcing a meeting.
    static let announceLead: TimeInterval = 5 * 60

    @Published private(set) var access: Access = .notDetermined
    @Published private(set) var meetings: [UpcomingMeeting] = []
    @Published private(set) var imminentMeeting: UpcomingMeeting?

    private let store = EKEventStore()
    private var refreshTimer: Timer?
    private var changeObserver: NSObjectProtocol?

    func start() {
        updateAccess()
        if access == .granted {
            beginUpdates()
        }
    }

    func requestAccess() {
        store.requestFullAccessToEvents { [weak self] granted, _ in
            Task { @MainActor in
                guard let self else { return }
                self.updateAccess()
                if granted {
                    self.beginUpdates()
                }
            }
        }
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    func join(_ meeting: UpcomingMeeting) {
        guard let url = meeting.joinURL else { return }
        NSWorkspace.shared.open(url)
    }

    private func updateAccess() {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            access = .granted
        case .notDetermined:
            access = .notDetermined
        default:
            access = .denied
            meetings = []
            imminentMeeting = nil
        }
    }

    private func beginUpdates() {
        guard refreshTimer == nil else {
            refresh()
            return
        }
        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: store,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }

        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 3
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
        refresh()
    }

    private func refresh() {
        guard access == .granted else { return }
        let now = Date()
        let predicate = store.predicateForEvents(
            withStart: now.addingTimeInterval(-Self.lateJoinWindow * 3),
            end: now.addingTimeInterval(Self.lookahead),
            calendars: nil
        )

        let upcoming = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.status != .canceled && $0.endDate > now }
            .filter { $0.startDate <= now.addingTimeInterval(Self.lookahead) }
            .sorted { $0.startDate < $1.startDate }
            .prefix(5)
            .map { event -> UpcomingMeeting in
                let link = MeetingLinkParser.link(in: event)
                return UpcomingMeeting(
                    id: event.calendarItemIdentifier + "\(event.startDate.timeIntervalSince1970)",
                    title: event.title?.isEmpty == false ? event.title : "Untitled event",
                    start: event.startDate,
                    end: event.endDate,
                    joinURL: link?.url,
                    service: link?.service,
                    calendarColor: event.calendar?.color
                )
            }

        let list = Array(upcoming)
        if list != meetings {
            meetings = list
        }

        let imminent = list.first { meeting in
            let untilStart = meeting.start.timeIntervalSince(now)
            return untilStart <= Self.announceLead && -untilStart <= Self.lateJoinWindow && meeting.end > now
        }
        if imminent != imminentMeeting {
            imminentMeeting = imminent
        }
    }
}

// MARK: - Views

struct CalendarView: View {
    @ObservedObject var calendar: CalendarMonitor

    var body: some View {
        switch calendar.access {
        case .notDetermined:
            permissionPrompt(
                text: "See your next meeting and join it in one click.",
                button: "Allow Calendar Access"
            ) { calendar.requestAccess() }
        case .denied:
            permissionPrompt(
                text: "Calendar access is off. Turn it on for Bezel in Privacy & Security.",
                button: "Open Privacy Settings"
            ) { calendar.openPrivacySettings() }
        case .granted:
            if let next = calendar.meetings.first {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    VStack(alignment: .leading, spacing: 8) {
                        NextMeetingCard(meeting: next, now: context.date) { calendar.join(next) }
                        ForEach(calendar.meetings.dropFirst().prefix(2)) { meeting in
                            MeetingRow(meeting: meeting, now: context.date) { calendar.join(meeting) }
                        }
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "calendar.badge.checkmark")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                    Text("Nothing in the next hour")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func permissionPrompt(text: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "calendar")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
            Button(button, action: action)
                .buttonStyle(ChipButtonStyle(tint: .white, isSelected: true))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct NextMeetingCard: View {
    let meeting: UpcomingMeeting
    let now: Date
    let onJoin: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 2)
                .fill(meeting.calendarColor.map { Color(nsColor: $0) } ?? .white)
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 3) {
                Text(meeting.title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(meeting.countdown(at: now))
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(meeting.isOngoing(at: now) ? Color.red.opacity(0.85) : Color.white.opacity(0.16)))
                    Text(meeting.start, format: .dateTime.hour().minute())
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                    if let service = meeting.service {
                        Text("· \(service)")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
            }
            Spacer(minLength: 8)
            if meeting.joinURL != nil {
                Button(action: onJoin) {
                    Label("Join", systemImage: "video.fill")
                        .font(.system(size: 12, weight: .bold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .foregroundStyle(.black)
                        .background(Capsule().fill(Color.white))
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
        .padding(10)
        .frame(height: 58)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.07)))
    }
}

private struct MeetingRow: View {
    let meeting: UpcomingMeeting
    let now: Date
    let onJoin: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(meeting.calendarColor.map { Color(nsColor: $0) } ?? .white)
                .frame(width: 6, height: 6)
            Text(meeting.title)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 6)
            Text(meeting.countdown(at: now))
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
            if meeting.joinURL != nil {
                Button("Join", action: onJoin)
                    .buttonStyle(ChipButtonStyle(tint: .white))
            }
        }
        .padding(.horizontal, 4)
    }
}
