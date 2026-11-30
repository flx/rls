import SwiftUI

/// A row of tick boxes, one per weekday, in the user's locale order.
struct WeekdayPicker: View {
    @Binding var weekdays: Set<Int>   // 1 = Sunday … 7 = Saturday

    private var orderedDays: [Int] {
        let first = Calendar.current.firstWeekday
        return (0..<7).map { (first - 1 + $0) % 7 + 1 }
    }

    var body: some View {
        HStack(spacing: 10) {
            ForEach(orderedDays, id: \.self) { day in
                let isOn = weekdays.contains(day)
                Button {
                    if isOn { weekdays.remove(day) } else { weekdays.insert(day) }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: isOn ? "checkmark.square.fill" : "square")
                            .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        Text(Calendar.current.shortStandaloneWeekdaySymbols[day - 1])
                            .font(.callout)
                    }
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Calendar.current.standaloneWeekdaySymbols[day - 1])
                .accessibilityValue(isOn ? "ticked" : "not ticked")
            }
        }
    }
}
