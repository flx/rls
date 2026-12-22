import SwiftUI
import UIKit

/// 24-hour overview: one row per outlet (grouped like the outlet menu), seven stacked lines per
/// row (one per weekday) showing when HomeKit's enabled automations keep the outlet on.
/// Clicking a row selects that outlet. The red "now" line and the highlighted weekday use each
/// home's own time zone, since the home hub runs the automations at that wall-clock time.
struct DayView: View {
    let homes: [HomeSummary]
    @Binding var selectedServiceID: String
    /// The time zone a home's automations run in (HomeKit doesn't expose it, so the user sets it).
    var timeZone: (UUID) -> TimeZone = { _ in .current }

    private let labelWidth: CGFloat = 150
    private let lineHeight: CGFloat = 3
    private let lineGap: CGFloat = 2

    /// Weekdays in the user's locale order (e.g. Mon…Sun), as Calendar weekday numbers.
    private let days: [Int] = {
        let first = Calendar.current.firstWeekday
        return (0..<7).map { (first - 1 + $0) % 7 + 1 }
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            legend
            axis
            ForEach(homes) { home in
                if homes.count > 1 {
                    Text(home.name).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
                ForEach(Array(groups(home).enumerated()), id: \.element.name) { index, group in
                    if index > 0 { Divider().padding(.leading, labelWidth + 8) }
                    ForEach(group.services) { service in
                        row(service, segments: segments(for: service, in: home), zone: timeZone(home.id))
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: Pieces

    private var legend: some View {
        TimelineView(.everyMinute) { timeline in
            let today = Self.weekday(timeline.date, in: legendZone)
            HStack(spacing: 12) {
                ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Self.color(index).opacity(day == today ? 1 : Self.otherDayOpacity))
                            .frame(width: 12, height: lineHeight)
                        Text(Calendar.current.shortStandaloneWeekdaySymbols[day - 1])
                            .font(.caption2.weight(day == today ? .bold : .regular))
                            .foregroundStyle(day == today ? .primary : .secondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var axis: some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: labelWidth, height: 1)
            GeometryReader { geo in
                ForEach(Array(stride(from: 0, through: 24, by: 3)), id: \.self) { hour in
                    Text(String(format: "%02d", hour))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .position(x: geo.size.width * CGFloat(hour) / 24, y: 6)
                }
            }
            .frame(height: 12)
        }
        .accessibilityHidden(true)
    }

    private func row(_ service: PowerService, segments: [OnSegment], zone: TimeZone) -> some View {
        let selected = service.id.uuidString == selectedServiceID
        let plotHeight = CGFloat(days.count) * lineHeight + CGFloat(days.count - 1) * lineGap
        return Button {
            selectedServiceID = service.id.uuidString
        } label: {
            HStack(spacing: 8) {
                Text(service.serviceName)
                    .font(.callout.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: labelWidth, alignment: .leading)
                // Redraws each minute so the "now" line moves.
                TimelineView(.everyMinute) { timeline in
                    Canvas { ctx, size in
                        draw(segments, now: Self.minuteOfDay(timeline.date, in: zone), today: Self.weekday(timeline.date, in: zone),
                             in: &ctx, size: size)
                    }
                }
                .frame(height: plotHeight)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .background(selected ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -6)
        .help(summary(service, segments))
        .accessibilityLabel(summary(service, segments))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Opacity of the other days' lines, so today's stands out.
    private static let otherDayOpacity = 0.35

    private func draw(_ segments: [OnSegment], now: Int, today: Int, in ctx: inout GraphicsContext, size: CGSize) {
        let x = { (minute: Int) in size.width * CGFloat(minute) / 1440 }
        // Recessive grid: every hour, stronger every 3 hours and at 00/12/24.
        for hour in 0...24 {
            var p = Path()
            p.move(to: CGPoint(x: x(hour * 60), y: 0))
            p.addLine(to: CGPoint(x: x(hour * 60), y: size.height))
            let opacity = hour % 12 == 0 ? 0.30 : hour % 3 == 0 ? 0.20 : 0.11
            ctx.stroke(p, with: .color(.secondary.opacity(opacity)), lineWidth: 0.5)
        }
        for (index, day) in days.enumerated() {
            let y = CGFloat(index) * (lineHeight + lineGap)
            // Faint track so an empty day still reads as "off".
            ctx.fill(Path(roundedRect: CGRect(x: 0, y: y, width: size.width, height: lineHeight), cornerRadius: lineHeight / 2),
                     with: .color(.secondary.opacity(day == today ? 0.2 : 0.08)))
            for seg in segments where seg.weekday == day {
                let rect = CGRect(x: x(seg.start), y: y, width: max(x(seg.end) - x(seg.start), 1.5), height: lineHeight)
                ctx.fill(Path(roundedRect: rect, cornerRadius: lineHeight / 2),
                         with: .color(Self.color(index).opacity(day == today ? 1 : Self.otherDayOpacity)))
            }
        }
        // Current time, on top of the day lines.
        var nowLine = Path()
        nowLine.move(to: CGPoint(x: x(now), y: 0))
        nowLine.addLine(to: CGPoint(x: x(now), y: size.height))
        ctx.stroke(nowLine, with: .color(.red), lineWidth: 1)
    }

    /// The legend's "today" follows the primary home (or the first one).
    private var legendZone: TimeZone {
        (homes.first(where: \.isPrimary) ?? homes.first).map { timeZone($0.id) } ?? .current
    }

    private static func calendar(_ zone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c
    }

    static func weekday(_ date: Date, in zone: TimeZone) -> Int { calendar(zone).component(.weekday, from: date) }

    static func minuteOfDay(_ date: Date, in zone: TimeZone) -> Int {
        let c = calendar(zone).dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    // MARK: Data

    private struct Group { let name: String; let services: [PowerService] }

    private func groups(_ home: HomeSummary) -> [Group] {
        var out: [Group] = []
        for service in home.services {   // already sorted by accessory, then service
            if out.last?.name == service.accessoryName {
                out[out.count - 1] = Group(name: service.accessoryName, services: out[out.count - 1].services + [service])
            } else {
                out.append(Group(name: service.accessoryName, services: [service]))
            }
        }
        return out
    }

    private func segments(for service: PowerService, in home: HomeSummary) -> [OnSegment] {
        let events = home.triggers.flatMap { t -> [SwitchEvent] in
            guard t.serviceID == service.id, t.isEnabled, let action = t.action, let weekday = t.weekday else { return [] }
            return t.minutes.map { SwitchEvent(weekday: weekday, minuteOfDay: $0, action: action) }
        }
        return DaySchedule.onSegments(events)
    }

    private func summary(_ service: PowerService, _ segments: [OnSegment]) -> String {
        guard !segments.isEmpty else { return "\(service.serviceName): no automations" }
        let fmt = { (m: Int) in String(format: "%02d:%02d", m / 60, m % 60) }
        let lines = days.compactMap { day -> String? in
            let s = segments.filter { $0.weekday == day }.sorted { $0.start < $1.start }
            guard !s.isEmpty else { return nil }
            let name = Calendar.current.shortStandaloneWeekdaySymbols[day - 1]
            return name + " " + s.map { "\(fmt($0.start))–\(fmt($0.end))" }.joined(separator: ", ")
        }
        return "\(service.serviceName) is on:\n" + lines.joined(separator: "\n")
    }

    // MARK: Colors

    /// Categorical slots 1–7 of the validated reference palette, light and dark steps
    /// (adjacent CVD ΔE ≥ 10, normal-vision ΔE ≥ 20 in both modes).
    private static let palette: [(light: UInt32, dark: UInt32)] = [
        (0x257de0, 0x338ced), (0xf47230, 0xe76624), (0x00b894, 0x00a888), (0xf2a600, 0xd28e05),
        (0xee7fac, 0xe24d8b), (0x008a17, 0x0aac23), (0x6a4ce2, 0x9887ef),
    ]

    static func color(_ index: Int) -> Color {
        let pair = palette[index % palette.count]
        return Color(UIColor { traits in
            UIColor(rgb: traits.userInterfaceStyle == .dark ? pair.dark : pair.light)
        })
    }
}

private extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 0xff) / 255, green: CGFloat((rgb >> 8) & 0xff) / 255,
                  blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
    }
}
