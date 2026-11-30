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

    // MARK: Schedule

    /// Deletes this outlet's app-made automations, then writes a fresh randomized week.
    @discardableResult
    func createSchedule(serviceID: UUID, settings: ScheduleSettings) async throws -> [PlannedFire] {
        guard settings.slots.contains(where: { !$0.weekdays.isEmpty }) else { throw ScheduleError.noSlots }
        guard let (home, service) = lookup(serviceID) else { throw ScheduleError.outletNotFound }
        guard let power = Self.powerCharacteristic(of: service) else { throw ScheduleError.noPowerCharacteristic }

        try await removeOwned(in: home, serviceID: serviceID)

        // Action sets are user-visible as scenes in the Home app; name them clearly.
        var actionSets: [PowerAction: HMActionSet] = [:]
        for action in PowerAction.allCases {
            let set = try await home.addActionSet(named: "\(Self.namePrefix)\(service.name) · \(action.rawValue)")
            try await set.addAction(HMCharacteristicWriteAction(characteristic: power, targetValue: (action == .on) as NSCopying))
            actionSets[action] = set
        }

        let plan = SchedulePlanner.plan(settings)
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
        }
        rebuild()
        return plan
    }

    func removeSchedule(serviceID: UUID) async throws {
        guard let (home, _) = lookup(serviceID) else { throw ScheduleError.outletNotFound }
        try await removeOwned(in: home, serviceID: serviceID)
        rebuild()
    }

    private func removeOwned(in home: HMHome, serviceID: UUID) async throws {
        for trigger in home.triggers where trigger.name.hasPrefix(Self.namePrefix)
            && trigger.actionSets.contains(where: { Self.target(of: $0)?.serviceID == serviceID }) {
            try await home.removeTrigger(trigger)
        }
        for set in home.actionSets where set.name.hasPrefix(Self.namePrefix)
            && Self.target(of: set)?.serviceID == serviceID {
            try await home.removeActionSet(set)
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
