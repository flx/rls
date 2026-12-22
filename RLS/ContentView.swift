import HomeKit
import SwiftUI

struct ContentView: View {
    @Environment(HomeStore.self) private var store
    @AppStorage("selectedServiceID") private var selectedServiceID = ""
    /// JSON: [serviceID: [TimeSlot]], so each outlet keeps its own slots.
    @AppStorage("slotsByService") private var slotsJSON = ""
    /// How many HomeKit requests a job keeps in flight at once (1 = one after another).
    @AppStorage("parallelRequests") private var parallelRequests = 1
    /// JSON: [homeID: time zone identifier]. HomeKit doesn't tell apps a home's time zone, and the
    /// Mac's may differ (e.g. when travelling), so the day view's "now" uses this one.
    @AppStorage("homeTimeZones") private var homeTimeZonesJSON = ""

    @State private var powerError: String?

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
                Section {
                    DayView(homes: store.homes, selectedServiceID: $selectedServiceID, timeZone: homeTimeZone)
                    ForEach(store.homes) { home in
                        timeZonePicker(home)
                    }
                } header: {
                    Text("Day view")
                } footer: {
                    Text("When each outlet is on, from its enabled automations in HomeKit. Click an outlet to configure it. The red line is the current time where the home is: the home hub runs automations at their clock time in the home's time zone, whatever this device's is.")
                }
                outletSection(selectedService)
                if let selected = selectedService {
                    scheduleSection(selected)
                    triggersSection(selected)
                }
                Section {
                    Stepper("Parallel HomeKit requests: \(parallelRequests)", value: $parallelRequests, in: 1...8)
                } header: {
                    Text("Speed")
                } footer: {
                    Text("How many HomeKit changes a re-roll sends at once. Each finished job shows its time and HomeKit call count, so you can compare settings.")
                }
            }
            .formStyle(.grouped)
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
                    set: { on in
                        powerError = nil
                        Task {
                            do { try await store.setPower(serviceID: service.id, on: on) }
                            catch { powerError = error.localizedDescription }
                        }
                    }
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
                if let powerError {
                    Text(powerError).foregroundStyle(.red).font(.caption)
                }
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
            let job = store.jobs[service.id]
            let suffix: String = if let job, job.isRunning {
                " · updating \(job.done)/\(job.total)"
            } else if count > 0 {
                " · \(count) automations"
            } else {
                ""
            }
            Text(service.serviceName + " — \(service.accessoryName), \(service.roomName)" + suffix)
                .tag(service.id.uuidString)
        }
    }

    private func scheduleSection(_ service: PowerService) -> some View {
        let slots = slotsBinding(for: service.id)
        let current = ScheduleSettings(slots: slots.wrappedValue)
        let busy = store.isBusy(service.id)
        return Section {
            Group {
                ForEach(slots) { $slot in
                    slotEditor($slot, canRemove: slots.wrappedValue.count > 1) {
                        slots.wrappedValue.removeAll { $0.id == slot.id }
                    }
                }
                Button("Add time slot", systemImage: "plus.circle") {
                    let last = slots.wrappedValue.last ?? Self.defaultSlot
                    slots.wrappedValue.append(TimeSlot(
                        onMinute: (last.offMinute + 60) % 1440, offMinute: (last.offMinute + 120) % 1440,
                        weekdays: last.weekdays, windowMinutes: last.windowMinutes, minutesBefore: last.minutesBefore))
                }
                .buttonStyle(.borderless)
            }
            .disabled(busy)

            ForEach(SchedulePlanner.problems(current), id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
            }

            Button(busy ? "Updating HomeKit…" : "Create / Re-roll") {
                store.startCreate(serviceID: service.id, settings: current, parallel: parallelRequests)
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy)

            jobStatus(store.jobs[service.id])
        } header: {
            Text("Schedule for \(service.serviceName)")
        } footer: {
            Text("On each ticked day, each on and off fires once at a random minute inside its slot's window. Each day's ons share one automation, as do its offs (\(current.automationCount) automations; HomeKit limits how many a home can have). Re-roll replaces only this outlet's “\(HomeStore.namePrefix)…” automations and scenes. Updates run in the background, so you can switch to another outlet meanwhile. Keep RLS as the front app until they finish: HomeKit pauses changes from apps in the background.")
        }
    }

    private func slotEditor(_ slot: Binding<TimeSlot>, canRemove: Bool, remove: @escaping () -> Void) -> some View {
        let s = slot.wrappedValue
        let r = s.offsetRange
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                TimeOfDayPicker(label: "On", minutes: slot.onMinute)
                Spacer()
                TimeOfDayPicker(label: "Off", minutes: slot.offMinute)
                if s.isOvernight {
                    Text("next day").font(.caption).foregroundStyle(.secondary)
                }
                Button("Remove slot", systemImage: "minus.circle", role: .destructive, action: remove)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(!canRemove)
            }
            WeekdayPicker(weekdays: slot.weekdays)
            HStack(spacing: 16) {
                Stepper("Window \(s.windowMinutes) min", value: slot.windowMinutes, in: 0...120, step: 5)
                    .fixedSize()
                Stepper("starts \(-r.lowerBound) min before",
                        value: slot.minutesBefore, in: 0...max(s.windowMinutes, 0))
                    .fixedSize()
                Spacer()
                Text("\(r.lowerBound) … +\(r.upperBound) min")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.callout)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func jobStatus(_ job: ScheduleJob?) -> some View {
        if let job {
            if job.isRunning {
                Label(store.isAppActive
                      ? "Keep RLS as the front app until this finishes: HomeKit only accepts changes from the active app."
                      : "Paused: HomeKit only accepts changes from the active app. Continues when you switch back to RLS.",
                      systemImage: store.isAppActive ? "info.circle" : "pause.circle")
                    .font(.caption)
                    .foregroundStyle(store.isAppActive ? Color.secondary : Color.orange)
                if job.total > 0 {
                    ProgressView(value: Double(job.done), total: Double(job.total)) {
                        Text("\(job.phase) · \(job.done) of \(job.total)").font(.caption)
                    }
                } else {
                    ProgressView { Text(job.phase).font(.caption) }
                }
            } else if let error = job.error {
                Text(error).foregroundStyle(.red).font(.caption)
            } else if let message = job.message {
                Text(message).foregroundStyle(.secondary).font(.caption)
            }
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
                    Text(t.minutes.isEmpty ? "--:--" : t.minutes.map { String(format: "%02d:%02d", $0 / 60, $0 % 60) }.joined(separator: ", "))
                        .monospacedDigit()
                    Text(t.action?.rawValue ?? "?").foregroundStyle(t.action == .on ? .green : .secondary)
                    Spacer()
                    if !t.isEnabled { Text("disabled").font(.caption).foregroundStyle(.orange) }
                }
            }
            if !triggers.isEmpty {
                Button("Remove all for this outlet", role: .destructive) {
                    store.startRemove(serviceID: service.id, parallel: parallelRequests)
                }
                .disabled(store.isBusy(service.id))
            }
        } header: {
            Text("Automations (\(triggers.count))")
        }
    }

    // MARK: Home time zone

    private func homeTimeZone(_ homeID: UUID) -> TimeZone {
        homeTimeZoneIDs[homeID.uuidString].flatMap(TimeZone.init(identifier:)) ?? .current
    }

    private var homeTimeZoneIDs: [String: String] {
        get { (try? JSONDecoder().decode([String: String].self, from: Data(homeTimeZonesJSON.utf8))) ?? [:] }
        nonmutating set { homeTimeZonesJSON = (try? String(decoding: JSONEncoder().encode(newValue), as: UTF8.self)) ?? "" }
    }

    private static let zoneIDs = TimeZone.knownTimeZoneIdentifiers.sorted()

    private func timeZonePicker(_ home: HomeSummary) -> some View {
        let selection = Binding(
            get: { homeTimeZone(home.id).identifier },
            set: { homeTimeZoneIDs[home.id.uuidString] = $0 }
        )
        let label = store.homes.count > 1 ? "Time zone of \(home.name)" : "Home time zone"
        return TimelineView(.everyMinute) { timeline in
            Picker(selection: selection) {
                ForEach(Self.zoneIDs, id: \.self) { id in
                    Text(id.replacingOccurrences(of: "_", with: " ")).tag(id)
                }
            } label: {
                Text(label)
                Text("Now \(timeline.date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: homeTimeZone(home.id)).weekday(.abbreviated)))"
                     + (homeTimeZoneIDs[home.id.uuidString] == nil ? " · not set, using this device's time zone" : ""))
            }
        }
    }

    // MARK: Helpers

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
}
