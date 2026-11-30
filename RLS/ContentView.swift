import HomeKit
import SwiftUI

struct ContentView: View {
    @Environment(HomeStore.self) private var store
    @AppStorage("selectedServiceID") private var selectedServiceID = ""
    @AppStorage("onMinute") private var onMinute = 18 * 60
    @AppStorage("offMinute") private var offMinute = 21 * 60
    @AppStorage("windowMinutes") private var windowMinutes = 20
    @AppStorage("minutesBefore") private var minutesBefore = 5

    @State private var isWorking = false
    @State private var status: String?
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("RLS")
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
                if let selected = selectedService {
                    outletSection(selected)
                    scheduleSection(selected)
                    triggersSection(selected)
                }
                ForEach(store.homes) { home in
                    Section {
                        if home.services.isEmpty {
                            Text("No outlets or switches found").foregroundStyle(.secondary)
                        }
                        ForEach(home.services) { service in
                            row(service)
                        }
                    } header: {
                        Text("Choose outlet · " + home.name + (home.isPrimary ? " (primary)" : ""))
                    } footer: {
                        Text(home.hubState)
                    }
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

    private func outletSection(_ service: PowerService) -> some View {
        Section("Outlet") {
            Toggle(isOn: Binding(
                get: { service.isOn ?? false },
                set: { on in run { try await store.setPower(serviceID: service.id, on: on) } }
            )) {
                VStack(alignment: .leading) {
                    Text(service.serviceName)
                    Text("\(service.accessoryName) · \(service.roomName)").font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(!service.isReachable)
        }
    }

    private func scheduleSection(_ service: PowerService) -> some View {
        Section {
            DatePicker("On around", selection: timeBinding($onMinute), displayedComponents: .hourAndMinute)
            DatePicker("Off around", selection: timeBinding($offMinute), displayedComponents: .hourAndMinute)
            Stepper("Window: \(windowMinutes) min", value: $windowMinutes, in: 0...120, step: 5)
            Stepper("Starts \(min(minutesBefore, windowMinutes)) min before", value: $minutesBefore, in: 0...windowMinutes)
            Button(isWorking ? "Working…" : "Create / Re-roll") {
                run {
                    let plan = try await store.createSchedule(serviceID: service.id, settings: settings)
                    status = "Created \(plan.count) automations."
                }
            }
            .buttonStyle(.borderedProminent)
            if let errorText {
                Text(errorText).foregroundStyle(.red).font(.caption)
            } else if let status {
                Text(status).foregroundStyle(.secondary).font(.caption)
            }
        } header: {
            Text("Schedule")
        } footer: {
            let r = settings.offsetRange
            Text("Each day fires once between \(r.lowerBound) and +\(r.upperBound) min of each time. Re-roll deletes every automation and scene named “\(HomeStore.namePrefix)…” in this home and writes a new week.")
        }
    }

    @ViewBuilder
    private func triggersSection(_ service: PowerService) -> some View {
        let triggers = store.home(id: service.homeID)?.triggers ?? []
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
                Button("Remove all", role: .destructive) {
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

    private func row(_ service: PowerService) -> some View {
        Button {
            selectedServiceID = service.id.uuidString
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(service.serviceName).font(.body)
                    Text("\(service.accessoryName) · \(service.roomName) · \(service.kind.rawValue)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                stateBadge(service)
                if service.id.uuidString == selectedServiceID {
                    Image(systemName: "checkmark").foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func stateBadge(_ service: PowerService) -> some View {
        if !service.isReachable {
            Text("Unreachable").font(.caption).foregroundStyle(.orange)
        } else if let isOn = service.isOn {
            Text(isOn ? "On" : "Off").font(.caption).foregroundStyle(isOn ? .green : .secondary)
        }
    }

    // MARK: Helpers

    private var settings: ScheduleSettings {
        ScheduleSettings(onMinute: onMinute, offMinute: offMinute, windowMinutes: windowMinutes, minutesBefore: minutesBefore)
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

    private func timeBinding(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(
            get: { Calendar.current.date(bySettingHour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60, second: 0, of: .now) ?? .now },
            set: {
                let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                minutes.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            }
        )
    }
}
