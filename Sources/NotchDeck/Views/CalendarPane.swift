import SwiftUI
import AppKit

struct CalendarPane: View {
    @ObservedObject var calendar: CalendarService

    var body: some View {
        Group {
            switch calendar.access {
            case .granted:
                if calendar.meetings.isEmpty { empty } else { agenda }
            case .notDetermined, .unknown:
                permission(prompt: true)
            case .denied:
                permission(prompt: false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { calendar.refreshAccess() }
    }

    // MARK: - Agenda

    private var agenda: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 4) {
                ForEach(calendar.meetings) { meeting in
                    MeetingRow(meeting: meeting,
                               onJoin: { calendar.join(meeting) },
                               onOpen: { calendar.openInCalendar(meeting) })
                }
            }
            .padding(.vertical, 1)
        }
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: "calendar")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.white.opacity(0.3))
            Text("Nothing on for the rest of the day")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Permission

    private func permission(prompt: Bool) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "calendar.badge.exclamationmark")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.white.opacity(0.35))

            Text(prompt ? "Calendar access needed" : "Calendar access denied")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))

            Text("Read-only — NotchDeck never creates or edits events.")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.4))

            HStack(spacing: 8) {
                if prompt {
                    button("Allow") { calendar.requestAccess() }
                }
                button("Open Settings") { calendar.openSettings() }
                button("Recheck") { calendar.refreshAccess() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Row

private struct MeetingRow: View {
    let meeting: CalendarService.Meeting
    let onJoin: () -> Void
    let onOpen: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 2)
                .fill(accent)
                .frame(width: 3, height: 26)

            VStack(alignment: .leading, spacing: 1) {
                Text(meeting.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(meeting.isAllDay ? "All day" : meeting.timeRange)
                    if let location = meeting.location, !location.isEmpty, meeting.joinURL == nil {
                        Text(location).lineLimit(1)
                    }
                }
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.35))
            }

            Spacer(minLength: 6)

            if !meeting.isAllDay {
                Text(meeting.countdown)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(meeting.isRunning ? Color.green : .white.opacity(0.45))
                    .monospacedDigit()
            }

            if meeting.joinURL != nil {
                Button(action: onJoin) {
                    Text("Join")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(meeting.isRunning ? Color.green : Color.white))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.white.opacity(hovering ? 0.10 : 0.05))
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: onOpen)
        .contextMenu {
            if meeting.joinURL != nil { Button("Join", action: onJoin) }
            Button("Show in Calendar", action: onOpen)
        }
    }

    private var accent: Color {
        guard let colour = meeting.calendarColour else { return Color.accentColor }
        return Color(nsColor: colour)
    }
}
