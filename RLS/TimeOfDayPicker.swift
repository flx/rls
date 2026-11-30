import SwiftUI

/// Hour and minute menus. Used instead of DatePicker because on Mac Catalyst the
/// time-only DatePicker opens nothing on click; it only edits when you click a digit and type.
struct TimeOfDayPicker: View {
    let label: String
    @Binding var minutes: Int          // minutes after midnight
    var minuteStep = 5

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
            Picker("\(label) hour", selection: hour) {
                ForEach(0..<24, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            Text(":")
            Picker("\(label) minute", selection: minute) {
                ForEach(minuteOptions, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        }
        .pickerStyle(.menu)
    }

    /// Step values plus the current minute if it's off-step (e.g. from an older version).
    private var minuteOptions: [Int] {
        let steps = Array(stride(from: 0, to: 60, by: minuteStep))
        return steps.contains(minutes % 60) ? steps : (steps + [minutes % 60]).sorted()
    }

    private var hour: Binding<Int> {
        Binding(get: { minutes / 60 }, set: { minutes = $0 * 60 + minutes % 60 })
    }

    private var minute: Binding<Int> {
        Binding(get: { minutes % 60 }, set: { minutes = (minutes / 60) * 60 + $0 })
    }
}
