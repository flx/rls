import HomeKit
import SwiftUI

struct ContentView: View {
    @Environment(HomeStore.self) private var store
    @AppStorage("selectedServiceID") private var selectedServiceID = ""
    /// JSON: [serviceID: [TimeSlot]], so each outlet keeps its own slots.
    @AppStorage("slotsByService") private var slotsJSON = ""
    @AppStorage("windowMinutes") private var windowMinutes = 20
    @AppStorage("minutesBefore") private var minutesBefore = 5

    @State private var isWorking = false
    @State private var status: String?
    @State private var errorText: String?

    private static let defaultSlot = TimeSlot(onMinute: 18 * 60, offMinute: 21 * 60)

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Random Light Switch")
                .toolbar {
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        Task { await store.refreshValues() }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.authorization.contains(.determined), !store.authorization.contains(.authorized) {
            ContentUnavailableView(
                "No HomeKit access",
                systemImage: "house.slash",
                description: Text("Allow RLS under System Settings › Privacy & Security › HomeKit.")
            )
        } else if !store.hasLoaded {
            ProgressView("Loading homes…")
        } else if store.homes.isEmpty {
            ContentUnavailableView("No homes", systemImage: "house")
        } else {
            Form {
                outletSection(selectedService)
                if let selected = selectedService {
                    scheduleSection(selected)
                    triggersSection(selected)
                }
            }
            .formStyle(.grouped)
            .disabled(isWorking)
        }
    }

    private var selectedService: PowerService? {
        UUID(uuidString: selectedServiceID).flatMap(store.service(id:))
    }

    // MARK: Sections

    private func outletSection(_ selected: PowerService?) -> some View {
        Section {
            Picker("Outlet", selection: $selectedServiceID) {
                if selected == nil {
                    Text("Choose…").tag("")
                }
                ForEach(store.homes) { home in
                    if store.homes.count > 1 {
                        Section(home.name) { outletOptions(home) }
                    } else {
                        outletOptions(home)
                    }
                }
            }
            .pickerStyle(.menu)

            if let service = selected {
                Toggle(isOn: Binding(
                    get: { service.isOn ?? false },
                    set: { on in run { try await store.setPower(serviceID: service.id, on: on) } }
                )) {
                    VStack(alignment: .leading) {
                        Text("Power")
                        Text(service.isReachable
                             ? "\(service.accessoryName) · \(service.roomName)"
                             : "\(service.accessoryName) is unreachable")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(!service.isReachable)
            }
        } header: {
            Text("Outlet")
        } footer: {
            Text(store.homes.map { $0.name + ": " + $0.hubState }.joined(separator: " · "))
        }
    }

    @ViewBuilder
    private func outletOptions(_ home: HomeSummary) -> some View {
        ForEach(home.services) { service in
            let count = home.triggers.filter { $0.serviceID == service.id }.count
            Text(service.serviceName
                 + " — \(service.accessoryName), \(service.roomName)"
                 + (count > 0 ? " · \(count) automations" : ""))
                .tag(service.id.uuidString)
        }
    }

    private func scheduleSection(_ service: PowerService) -> some View {
        let slots = slotsBinding(for: service.id)
        let current = settings(slots.wrappedValue)
        return Section {
            ForEach(slots) { $slot in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        TimeOfDayPicker(label: "On", minutes: $slot.onMinute)
                        Spacer()
                        TimeOfDayPicker(label: "Off", minutes: $slot.offMinute)
                        if slot.isOvernight {
                            Text("next day").font(.caption).foregroundStyle(.secondary)
                        }
                        Button("Remove slot", systemImage: "minus.circle", role: .destructive) {
                            slots.wrappedValue.removeAll { $0.id == slot.id }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .disabled(slots.wrappedValue.count == 1)
                    }
                    WeekdayPicker(weekdays: $slot.weekdays)
                }
                .padding(.vertical, 2)
            }
            Button("Add time slot", systemImage: "plus.circle") {
                let last = slots.wrappedValue.last ?? Self.defaultSlot
                slots.wrappedValue.append(TimeSlot(onMinute: (last.offMinute + 60) % 1440, offMinute: (last.offMinute + 120) % 1440, weekdays: last.weekdays))
            }
            .buttonStyle(.borderless)

            Stepper("Window: \(windowMinutes) min", value: $windowMinutes, in: 0...120, step: 5)
            Stepper("Starts \(min(minutesBefore, windowMinutes)) min before", value: $minutesBefore, in: 0...max(windowMinutes, 0))

            ForEach(SchedulePlanner.problems(current), id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
            }

            Button(isWorking ? "Working…" : "Create / Re-roll") {
                run {
                    let plan = try await store.createSchedule(serviceID: service.id, settings: current)
                    status = "Created \(plan.count) automations for \(service.serviceName)."
                }
            }
            .buttonStyle(.borderedProminent)
            if let errorText {
                Text(errorText).foregroundStyle(.red).font(.caption)
            } else if let status {
                Text(status).foregroundStyle(.secondary).font(.caption)
            }
        } header: {
            Text("Schedule for \(service.serviceName)")
        } footer: {
            let r = current.offsetRange
            Text("On each ticked day, each on and off fires once between \(r.lowerBound) and +\(r.upperBound) min of its time (\(current.slots.reduce(0) { $0 + $1.weekdays.count * 2 }) automations). Re-roll replaces only this outlet's “\(HomeStore.namePrefix)…” automations and scenes.")
        }
    }

    @ViewBuilder
    private func triggersSection(_ service: PowerService) -> some View {
        let triggers = (store.home(id: service.homeID)?.triggers ?? []).filter { $0.serviceID == service.id }
        Section {
            if triggers.isEmpty {
                Text("None yet").foregroundStyle(.secondary)
            }
            ForEach(triggers) { t in
                HStack {
                    Text(t.weekday.map { SchedulePlanner.weekdaySymbols[$0 - 1] } ?? "?").frame(width: 40, alignment: .leading)
                    Text(String(format: "%02d:%02d", t.hour ?? 0, t.minute ?? 0)).monospacedDigit()
                    Text(t.action?.rawValue ?? "?").foregroundStyle(t.action == .on ? .green : .secondary)
                    Spacer()
                    if !t.isEnabled { Text("disabled").font(.caption).foregroundStyle(.orange) }
                }
            }
            if !triggers.isEmpty {
                Button("Remove all for this outlet", role: .destructive) {
                    run {
                        try await store.removeSchedule(serviceID: service.id)
                        status = "Removed."
                    }
                }
            }
        } header: {
            Text("Automations (\(triggers.count))")
        }
    }

    // MARK: Helpers

    private func settings(_ slots: [TimeSlot]) -> ScheduleSettings {
        ScheduleSettings(slots: slots, windowMinutes: windowMinutes, minutesBefore: minutesBefore)
    }

    private var slotsByService: [String: [TimeSlot]] {
        get { (try? JSONDecoder().decode([String: [TimeSlot]].self, from: Data(slotsJSON.utf8))) ?? [:] }
        nonmutating set { slotsJSON = (try? String(decoding: JSONEncoder().encode(newValue), as: UTF8.self)) ?? "" }
    }

    private func slotsBinding(for serviceID: UUID) -> Binding<[TimeSlot]> {
        let key = serviceID.uuidString
        return Binding(
            get: { slotsByService[key] ?? [Self.defaultSlot] },
            set: { slotsByService[key] = $0 }
        )
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        isWorking = true
        errorText = nil
        status = nil
        Task {
            do { try await work() } catch { errorText = error.localizedDescription }
            isWorking = false
        }
    }
}
