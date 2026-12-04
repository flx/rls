import Foundation
import HomeKit

/// A trigger this app created, as read back from HomeKit.
struct ScheduledTrigger: Identifiable, Hashable {
    let id: UUID
    let name: String
    let serviceID: UUID?     // outlet the trigger's action set switches
    let action: PowerAction?
    let weekday: Int?        // 1 = Sunday
    let hour: Int?
    let minute: Int?
    let isEnabled: Bool

    var sortKey: Int { ((weekday ?? 8) - 1) * 1440 + (hour ?? 0) * 60 + (minute ?? 0) }
}

/// Progress of a background create/remove for one outlet.
struct ScheduleJob: Sendable {
    enum Kind: Sendable { case create, remove }

    let kind: Kind
    var phase = "Starting"
    var done = 0
    var total = 0
    var isRunning = true
    var message: String?
    var error: String?

    mutating func update(phase: String, done: Int, total: Int) {
        self.phase = phase
        self.done = done
        self.total = total
    }

    mutating func finish(message: String) {
        isRunning = false
        self.message = message
    }

    mutating func fail(_ error: String) {
        isRunning = false
        self.error = error
    }
}

enum ScheduleError: LocalizedError {
    case outletNotFound
    case noPowerCharacteristic
    case noSlots

    var errorDescription: String? {
        switch self {
        case .outletNotFound: "The selected outlet is no longer in HomeKit."
        case .noPowerCharacteristic: "The selected service has no power-state characteristic."
        case .noSlots: "Add a time slot and tick at least one day."
        }
    }
}

extension HomeStore {
    /// Triggers and action sets are owned by the app when their name starts with this prefix.
    /// Re-roll for an outlet removes only owned items whose actions switch *that* outlet.
    static let namePrefix = "RLS "

    // MARK: Manual control

    func setPower(serviceID: UUID, on: Bool) async throws {
        guard let (_, service) = lookup(serviceID) else { throw ScheduleError.outletNotFound }
        guard let power = Self.powerCharacteristic(of: service) else { throw ScheduleError.noPowerCharacteristic }
        try await power.writeValue(on)
        rebuild()
    }

    // MARK: Background jobs

    /// Starts writing a fresh randomized schedule for one outlet in the background.
    /// Other outlets can be configured (and updated) while it runs.
    func startCreate(serviceID: UUID, settings: ScheduleSettings) {
        startJob(serviceID: serviceID, kind: .create) { store, report in
            let plan = try await store.createSchedule(serviceID: serviceID, settings: settings, report: report)
            return "Created \(plan.count) automations."
        }
    }

    /// Starts removing this outlet's automations and scenes in the background.
    func startRemove(serviceID: UUID) {
        startJob(serviceID: serviceID, kind: .remove) { store, report in
            let removed = try await store.removeSchedule(serviceID: serviceID, report: report)
            return "Removed \(removed) items."
        }
    }

    func isBusy(_ serviceID: UUID) -> Bool { jobs[serviceID]?.isRunning == true }

    private func startJob(serviceID: UUID, kind: ScheduleJob.Kind,
                          _ work: @escaping @MainActor (HomeStore, @escaping Progress) async throws -> String) {
        guard !isBusy(serviceID) else { return }
        jobs[serviceID] = ScheduleJob(kind: kind)
        Task { @MainActor in
            do {
                let message = try await work(self) { phase, done, total in
                    self.jobs[serviceID]?.update(phase: phase, done: done, total: total)
                }
                jobs[serviceID]?.finish(message: message)
            } catch {
                jobs[serviceID]?.fail(error.localizedDescription)
            }
            rebuild()
        }
    }

    // MARK: Schedule

    typealias Progress = @MainActor (_ phase: String, _ done: Int, _ total: Int) -> Void

    /// Deletes this outlet's app-made automations, then writes a fresh randomized week.
    @discardableResult
    func createSchedule(serviceID: UUID, settings: ScheduleSettings, report: Progress = { _, _, _ in }) async throws -> [PlannedFire] {
        guard settings.slots.contains(where: { !$0.weekdays.isEmpty }) else { throw ScheduleError.noSlots }
        guard let (home, service) = lookup(serviceID) else { throw ScheduleError.outletNotFound }
        guard let power = Self.powerCharacteristic(of: service) else { throw ScheduleError.noPowerCharacteristic }

        let plan = SchedulePlanner.plan(settings)
        let old = ownedItems(in: home, serviceID: serviceID)
        let total = old.triggers.count + old.actionSets.count + PowerAction.allCases.count + plan.count
        var done = 0

        try await remove(old, from: home) { phase in done += 1; report(phase, done, total) }

        // Action sets are user-visible as scenes in the Home app; name them clearly.
        var actionSets: [PowerAction: HMActionSet] = [:]
        for action in PowerAction.allCases {
            let set = try await home.addActionSet(named: "\(Self.namePrefix)\(service.name) · \(action.rawValue)")
            try await set.addAction(HMCharacteristicWriteAction(characteristic: power, targetValue: (action == .on) as NSCopying))
            actionSets[action] = set
            done += 1; report("Creating scenes", done, total)
        }

        for fire in plan {
            let day = SchedulePlanner.weekdaySymbols[fire.weekday - 1]
            let name = String(format: "%@%@ · S%d %@ %@ %02d:%02d",
                              Self.namePrefix, service.name, fire.slot + 1, fire.action.rawValue, day, fire.hour, fire.minute)
            let event = HMCalendarEvent(fire: DateComponents(hour: fire.hour, minute: fire.minute))
            let trigger = HMEventTrigger(
                name: name,
                events: [event],
                end: nil,
                recurrences: [DateComponents(weekday: fire.weekday)],
                predicate: nil
            )
            try await home.addTrigger(trigger)
            try await trigger.addActionSet(actionSets[fire.action]!)
            try await trigger.enable(true)
            done += 1; report("Creating automations", done, total)
        }
        rebuild()
        return plan
    }

    /// Removes this outlet's app-made automations and scenes; returns how many items were removed.
    @discardableResult
    func removeSchedule(serviceID: UUID, report: Progress = { _, _, _ in }) async throws -> Int {
        guard let (home, _) = lookup(serviceID) else { throw ScheduleError.outletNotFound }
        let old = ownedItems(in: home, serviceID: serviceID)
        let total = old.triggers.count + old.actionSets.count
        var done = 0
        try await remove(old, from: home) { phase in done += 1; report(phase, done, total) }
        rebuild()
        return total
    }

    private func ownedItems(in home: HMHome, serviceID: UUID) -> (triggers: [HMTrigger], actionSets: [HMActionSet]) {
        let triggers = home.triggers.filter { trigger in
            trigger.name.hasPrefix(Self.namePrefix)
                && trigger.actionSets.contains(where: { Self.target(of: $0)?.serviceID == serviceID })
        }
        let sets = home.actionSets.filter { set in
            set.name.hasPrefix(Self.namePrefix) && Self.target(of: set)?.serviceID == serviceID
        }
        return (triggers, sets)
    }

    private func remove(_ items: (triggers: [HMTrigger], actionSets: [HMActionSet]), from home: HMHome,
                        step: (String) -> Void) async throws {
        for trigger in items.triggers {
            try await home.removeTrigger(trigger)
            step("Removing old automations")
        }
        for set in items.actionSets {
            try await home.removeActionSet(set)
            step("Removing old scenes")
        }
    }

    /// The outlet and on/off value an action set writes, if it's a single power-state write.
    static func target(of set: HMActionSet) -> (serviceID: UUID, action: PowerAction)? {
        for case let write as HMCharacteristicWriteAction<NSCopying> in set.actions
        where write.characteristic.characteristicType == HMCharacteristicTypePowerState {
            guard let id = write.characteristic.service?.uniqueIdentifier,
                  let value = write.targetValue as? Bool else { continue }
            return (id, value ? .on : .off)
        }
        return nil
    }

    static func ownedTriggers(in home: HMHome) -> [ScheduledTrigger] {
        home.triggers.filter { $0.name.hasPrefix(namePrefix) }.map { trigger in
            let event = trigger as? HMEventTrigger
            let fire = (event?.events.first as? HMCalendarEvent)?.fireDateComponents
            let target = trigger.actionSets.lazy.compactMap(Self.target(of:)).first
            return ScheduledTrigger(
                id: trigger.uniqueIdentifier,
                name: trigger.name,
                serviceID: target?.serviceID,
                action: target?.action,
                weekday: event?.recurrences?.first?.weekday,
                hour: fire?.hour,
                minute: fire?.minute,
                isEnabled: trigger.isEnabled
            )
        }
        .sorted { $0.sortKey < $1.sortKey }
    }
}
