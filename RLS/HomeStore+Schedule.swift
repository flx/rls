import Foundation
import HomeKit

/// A trigger this app created, as read back from HomeKit.
struct ScheduledTrigger: Identifiable, Hashable {
    let id: UUID
    let name: String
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

    var errorDescription: String? {
        switch self {
        case .outletNotFound: "The selected outlet is no longer in HomeKit."
        case .noPowerCharacteristic: "The selected service has no power-state characteristic."
        }
    }
}

extension HomeStore {
    /// Every trigger and action set whose name starts with this prefix is owned by the app
    /// and is deleted on re-roll.
    static let namePrefix = "RLS "

    static func isOwned(_ name: String) -> Bool { name.hasPrefix(namePrefix) }

    // MARK: Manual control

    func setPower(serviceID: UUID, on: Bool) async throws {
        guard let (_, service) = lookup(serviceID) else { throw ScheduleError.outletNotFound }
        guard let power = Self.powerCharacteristic(of: service) else { throw ScheduleError.noPowerCharacteristic }
        try await power.writeValue(on)
        rebuild()
    }

    // MARK: Schedule

    /// Deletes everything this app created in the outlet's home, then writes a fresh randomized week.
    @discardableResult
    func createSchedule(serviceID: UUID, settings: ScheduleSettings) async throws -> [PlannedFire] {
        guard let (home, service) = lookup(serviceID) else { throw ScheduleError.outletNotFound }
        guard let power = Self.powerCharacteristic(of: service) else { throw ScheduleError.noPowerCharacteristic }

        try await removeOwned(in: home)

        // Action sets are user-visible as scenes in the Home app; name them clearly.
        var actionSets: [PowerAction: HMActionSet] = [:]
        for action in PowerAction.allCases {
            let set = try await home.addActionSet(named: "\(Self.namePrefix)\(service.name) \(action.rawValue)")
            try await set.addAction(HMCharacteristicWriteAction(characteristic: power, targetValue: (action == .on) as NSCopying))
            actionSets[action] = set
        }

        let plan = SchedulePlanner.plan(settings)
        for fire in plan {
            let day = SchedulePlanner.weekdaySymbols[fire.weekday - 1]
            let name = String(format: "%@%@ %@ %@ %02d:%02d", Self.namePrefix, service.name, fire.action.rawValue, day, fire.hour, fire.minute)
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
        try await removeOwned(in: home)
        rebuild()
    }

    private func removeOwned(in home: HMHome) async throws {
        for trigger in home.triggers where Self.isOwned(trigger.name) {
            try await home.removeTrigger(trigger)
        }
        for set in home.actionSets where Self.isOwned(set.name) {
            try await home.removeActionSet(set)
        }
    }

    static func ownedTriggers(in home: HMHome) -> [ScheduledTrigger] {
        home.triggers.filter { isOwned($0.name) }.map { trigger in
            let event = trigger as? HMEventTrigger
            let fire = (event?.events.first as? HMCalendarEvent)?.fireDateComponents
            let setName = trigger.actionSets.first?.name ?? ""
            let action: PowerAction? = setName.hasSuffix(" On") ? .on : setName.hasSuffix(" Off") ? .off : nil
            return ScheduledTrigger(
                id: trigger.uniqueIdentifier,
                name: trigger.name,
                action: action,
                weekday: event?.recurrences?.first?.weekday,
                hour: fire?.hour,
                minute: fire?.minute,
                isEnabled: trigger.isEnabled
            )
        }
        .sorted { $0.sortKey < $1.sortKey }
    }
}
