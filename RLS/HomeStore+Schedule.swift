import Foundation
import HomeKit

/// A trigger this app created, as read back from HomeKit.
struct ScheduledTrigger: Identifiable, Hashable {
    let id: UUID
    let name: String
    let serviceID: UUID?     // outlet the trigger's action set switches
    let action: PowerAction?
    let weekday: Int?        // 1 = Sunday
    /// Fire times in minutes after midnight, sorted (one per slot that fires this day).
    let minutes: [Int]
    let isEnabled: Bool

    var sortKey: Int { ((weekday ?? 8) - 1) * 1440 + (minutes.first ?? 0) }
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

/// Counts HomeKit calls made by a job.
@MainActor
final class CallCounter {
    private(set) var count = 0
    private(set) var retries = 0
    private(set) var pauses = 0
    private let store: HomeStore

    init(store: HomeStore) { self.store = store }

    /// Runs one HomeKit call. HomeKit rejects requests from apps that aren't frontmost with
    /// "Request not handled" (HMFErrorDomain 2, logged by homed as "Missing background policy"),
    /// so the call waits while RLS is in the background and is re-sent when it's active again.
    /// Other failures are retried up to 3 times (after 1, 2, 4 s).
    func call<T>(_ what: String, _ body: () async throws -> T) async throws -> T {
        var delay: UInt64 = 1
        var attempt = 0
        while true {
            await store.waitUntilActive()
            count += 1
            do {
                return try await body()
            } catch {
                let ns = error as NSError
                // "Already exists" won't change on retry; let the caller deal with it.
                if ns.domain == HMErrorDomain && ns.code == HMError.Code.alreadyExists.rawValue {
                    throw HomeKitCallError(what: what, underlying: error)
                }
                if ns.domain == "HMFErrorDomain" && ns.code == 2 {
                    // The resign-active notification can arrive just after the rejection.
                    try await Task.sleep(nanoseconds: 500_000_000)
                    if !store.isAppActive {
                        pauses += 1
                        continue        // wait for the foreground; doesn't count as a failed attempt
                    }
                }
                attempt += 1
                guard attempt <= 3 else { throw HomeKitCallError(what: what, underlying: error) }
                retries += 1
                try await Task.sleep(nanoseconds: delay * 1_000_000_000)
                delay *= 2
            }
        }
    }
}

/// A HomeKit call that still failed after retries, with the step and HomeKit's error code.
struct HomeKitCallError: LocalizedError {
    let what: String
    let underlying: Error

    var isAlreadyExists: Bool {
        let ns = underlying as NSError
        return ns.domain == HMErrorDomain && ns.code == HMError.Code.alreadyExists.rawValue
    }

    var errorDescription: String? {
        let ns = underlying as NSError
        let code = ns.domain == HMErrorDomain ? "HomeKit error \(ns.code)" : "\(ns.domain) \(ns.code)"
        return "\(what.prefix(1).uppercased())\(what.dropFirst()) failed: \(ns.localizedDescription) (\(code)). Press the button again to continue where it stopped."
    }
}

/// Timing of a finished job, shown so different settings can be compared.
struct JobStats: Sendable {
    let verb: String
    let items: Int
    let detail: String?
    let calls: Int
    var retries = 0
    var pauses = 0
    let parallel: Int
    let duration: Duration

    var seconds: Double { Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18 }

    var summary: String {
        let perCall = calls > 0 ? seconds / Double(calls) : 0
        var s = "\(verb) \(items) in \(String(format: "%.1f", seconds)) s"
        if let detail { s += " (\(detail))" }
        s += " · \(calls) HomeKit calls, \(String(format: "%.2f", perCall)) s each, \(parallel) parallel"
        if retries > 0 { s += ", \(retries) retried" }
        if pauses > 0 { s += ", paused \(pauses)× while RLS was in the background (time includes the pause)" }
        return s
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
    func startCreate(serviceID: UUID, settings: ScheduleSettings, parallel: Int = 1) {
        startJob(serviceID: serviceID, kind: .create) { store, report in
            let stats = try await store.createSchedule(serviceID: serviceID, settings: settings, parallel: parallel, report: report)
            return stats.summary
        }
    }

    /// Starts removing this outlet's automations and scenes in the background.
    func startRemove(serviceID: UUID, parallel: Int = 1) {
        startJob(serviceID: serviceID, kind: .remove) { store, report in
            let stats = try await store.removeSchedule(serviceID: serviceID, parallel: parallel, report: report)
            return stats.summary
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

    /// Writes a fresh randomized week for this outlet. Automations that already exist for the same
    /// slot/action/day are moved to their new time in place (1 HomeKit call instead of ~4); only
    /// missing ones are created and leftovers removed. Existing scenes are reused.
    @discardableResult
    func createSchedule(serviceID: UUID, settings: ScheduleSettings, parallel: Int = 1,
                        report: @escaping Progress = { _, _, _ in }) async throws -> JobStats {
        guard settings.slots.contains(where: { !$0.weekdays.isEmpty }) else { throw ScheduleError.noSlots }
        guard let (home, service) = lookup(serviceID) else { throw ScheduleError.outletNotFound }
        guard let power = Self.powerCharacteristic(of: service) else { throw ScheduleError.noPowerCharacteristic }
        let clock = ContinuousClock(), started = clock.now
        let counter = CallCounter(store: self)

        let owned = ownedItems(in: home, serviceID: serviceID, serviceName: service.name)

        // Keep one scene per action; reuse an empty one with the right name; duplicates go.
        let sceneName = { (action: PowerAction) in "\(Self.namePrefix)\(service.name) · \(action.rawValue)" }
        var scenes: [PowerAction: HMActionSet] = [:]
        var emptyScenes: [PowerAction: HMActionSet] = [:]
        var extraScenes: [HMActionSet] = []
        for set in owned.actionSets {
            if let action = Self.target(of: set)?.action, scenes[action] == nil {
                scenes[action] = set
            } else if set.actions.isEmpty, let action = PowerAction.allCases.first(where: { sceneName($0) == set.name }),
                      emptyScenes[action] == nil {
                emptyScenes[action] = set
            } else {
                extraScenes.append(set)
            }
        }
        for (action, set) in emptyScenes where scenes[action] != nil { extraScenes.append(set) }
        emptyScenes = emptyScenes.filter { scenes[$0.key] == nil }

        // Existing automations we can move: per-day name, one of our scenes, calendar events only,
        // recurring on the named weekday. Half-finished ones (no scene attached, or not enabled)
        // are repaired while moving. Older per-slot automations don't parse and are replaced.
        var reusable: [TriggerKey: HMEventTrigger] = [:]
        var existing: [TriggerKey: [Int]] = [:]
        var needsScene: Set<TriggerKey> = []
        var stale: [HMTrigger] = []
        for trigger in owned.triggers {
            let linked = trigger.actionSets
            if let event = trigger as? HMEventTrigger,
               let key = TriggerKey(triggerName: trigger.name), reusable[key] == nil,
               let scene = scenes[key.action] ?? emptyScenes[key.action],
               linked.isEmpty || (linked.count == 1 && linked[0] === scene),
               let minutes = Self.calendarMinutes(of: event),
               event.recurrences?.count == 1, event.recurrences?.first?.weekday == key.weekday {
                reusable[key] = event
                existing[key] = minutes
                if linked.isEmpty { needsScene.insert(key) }
            } else {
                stale.append(trigger)
            }
        }

        let plan = SchedulePlanner.plan(settings)
        let groups = SchedulePlanner.group(plan)
        let r = Reconciliation.make(plan: groups, existing: existing)
        let missingScenes = PowerAction.allCases.filter { scenes[$0] == nil }  // includes empty ones to fill
        let total = stale.count + r.removes.count + missingScenes.count + r.updates.count + r.creates.count + extraScenes.count
        var done = 0
        let step: @MainActor (String) -> Void = { phase in done += 1; report(phase, done, total) }

        // 1. Remove automations we can't reuse first, so they free room under HomeKit's limit.
        let toRemove = stale + r.removes.compactMap { reusable[$0] }
        try await runConcurrently(toRemove.map { trigger in { @MainActor in
            try await counter.call("removing an automation") { try await home.removeTrigger(trigger) }
            step("Removing old automations")
        } }, limit: parallel)

        // 2. Scenes (user-visible in the Home app).
        for action in missingScenes {
            let set: HMActionSet
            if let empty = emptyScenes[action] {
                set = empty
            } else {
                set = try await counter.call("creating a scene") { try await home.addActionSet(named: sceneName(action)) }
            }
            try await counter.call("adding the switch to a scene") {
                try await set.addAction(HMCharacteristicWriteAction(characteristic: power, targetValue: (action == .on) as NSCopying))
            }
            scenes[action] = set
            step("Creating scenes")
        }

        // 3. Move existing automations, create missing ones.
        var ops: [@MainActor () async throws -> Void] = []
        for u in r.updates {
            guard let trigger = reusable[u.key] else { continue }
            let repairScene = needsScene.contains(u.key)
            let scene = scenes[u.key.action]
            ops.append { @MainActor in
                if u.timesChanged {
                    try await counter.call("moving an automation") { try await trigger.updateEvents(Self.calendarEvents(u.minutes)) }
                }
                if repairScene, let scene {
                    try await counter.call("linking an automation to its scene") { try await trigger.addActionSet(scene) }
                }
                if !trigger.isEnabled {
                    try await counter.call("enabling an automation") { try await trigger.enable(true) }
                }
                step("Moving automations")
            }
        }
        for item in r.creates {
            let scene = scenes[item.key.action]!
            let name = "\(Self.namePrefix)\(service.name) · \(item.key.suffix)"
            let weekday = item.key.weekday
            ops.append { @MainActor in
                let trigger = HMEventTrigger(
                    name: name,
                    events: Self.calendarEvents(item.minutes),
                    end: nil,
                    recurrences: [DateComponents(weekday: weekday)],
                    predicate: nil
                )
                do {
                    try await counter.call("creating an automation") { try await home.addTrigger(trigger) }
                } catch let error as HomeKitCallError where error.isAlreadyExists {
                    // A leftover with this name that we didn't recognise: adopt and fix it.
                    guard let other = home.triggers.first(where: { $0.name == name }) as? HMEventTrigger,
                          other.actionSets.allSatisfy({ $0 === scene || $0.actions.isEmpty }) else { throw error }
                    try await counter.call("moving an automation") { try await other.updateEvents(Self.calendarEvents(item.minutes)) }
                    try await counter.call("moving an automation to another day") {
                        try await other.updateRecurrences([DateComponents(weekday: weekday)])
                    }
                    if !other.actionSets.contains(where: { $0 === scene }) {
                        try await counter.call("linking an automation to its scene") { try await other.addActionSet(scene) }
                    }
                    if !other.isEnabled {
                        try await counter.call("enabling an automation") { try await other.enable(true) }
                    }
                    step("Creating automations")
                    return
                }
                try await counter.call("linking an automation to its scene") { try await trigger.addActionSet(scene) }
                try await counter.call("enabling an automation") { try await trigger.enable(true) }
                step("Creating automations")
            }
        }
        try await runConcurrently(ops, limit: parallel)

        // 4. Duplicate scenes, now that no automation uses them.
        for set in extraScenes {
            try await counter.call("removing a scene") { try await home.removeActionSet(set) }
            step("Removing old scenes")
        }

        rebuild()
        return JobStats(verb: "Scheduled", items: plan.count,
                        detail: "\(groups.count) automations: \(r.updates.count) moved, \(r.creates.count) created, \(toRemove.count) removed",
                        calls: counter.count, retries: counter.retries, pauses: counter.pauses, parallel: parallel, duration: clock.now - started)
    }

    /// Removes this outlet's app-made automations and scenes.
    @discardableResult
    func removeSchedule(serviceID: UUID, parallel: Int = 1, report: @escaping Progress = { _, _, _ in }) async throws -> JobStats {
        guard let (home, service) = lookup(serviceID) else { throw ScheduleError.outletNotFound }
        let clock = ContinuousClock(), started = clock.now
        let counter = CallCounter(store: self)
        let old = ownedItems(in: home, serviceID: serviceID, serviceName: service.name)
        let total = old.triggers.count + old.actionSets.count
        var done = 0
        let step: @MainActor (String) -> Void = { phase in done += 1; report(phase, done, total) }
        try await runConcurrently(old.triggers.map { trigger in { @MainActor in
            try await counter.call("removing an automation") { try await home.removeTrigger(trigger) }
            step("Removing automations")
        } }, limit: parallel)
        for set in old.actionSets {
            try await counter.call("removing a scene") { try await home.removeActionSet(set) }
            step("Removing scenes")
        }
        rebuild()
        return JobStats(verb: "Removed", items: total, detail: nil,
                        calls: counter.count, retries: counter.retries, pauses: counter.pauses, parallel: parallel, duration: clock.now - started)
    }

    /// Items this app made for the outlet: named "RLS …" and switching this outlet, or left
    /// half-finished by an interrupted run (nothing attached, named "RLS <outlet> · …").
    private func ownedItems(in home: HMHome, serviceID: UUID, serviceName: String)
        -> (triggers: [HMTrigger], actionSets: [HMActionSet]) {
        let ours = "\(Self.namePrefix)\(serviceName) · "
        let triggers = home.triggers.filter { trigger in
            trigger.name.hasPrefix(Self.namePrefix)
                && (trigger.actionSets.contains(where: { Self.target(of: $0)?.serviceID == serviceID })
                    || (trigger.name.hasPrefix(ours) && trigger.actionSets.allSatisfy { $0.actions.isEmpty }))
        }
        let sets = home.actionSets.filter { set in
            set.name.hasPrefix(Self.namePrefix)
                && (Self.target(of: set)?.serviceID == serviceID || (set.name.hasPrefix(ours) && set.actions.isEmpty))
        }
        return (triggers, sets)
    }

    /// Runs the operations with at most `limit` in flight at once (all on the main actor;
    /// they overlap while waiting for HomeKit). Stops at the first error.
    private func runConcurrently(_ ops: [@MainActor () async throws -> Void], limit: Int) async throws {
        let limit = max(1, limit)
        if limit == 1 {
            for op in ops { try await op() }
            return
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            var next = 0
            while next < min(limit, ops.count) {
                let op = ops[next]; next += 1
                group.addTask { try await op() }
            }
            while try await group.next() != nil {
                if next < ops.count {
                    let op = ops[next]; next += 1
                    group.addTask { try await op() }
                }
            }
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

    /// One calendar event per fire time (minutes after midnight); the automation fires at each.
    static func calendarEvents(_ minutes: [Int]) -> [HMCalendarEvent] {
        minutes.map { HMCalendarEvent(fire: DateComponents(hour: $0 / 60, minute: $0 % 60)) }
    }

    /// The fire times of a trigger made only of time-of-day calendar events, sorted; nil otherwise.
    static func calendarMinutes(of trigger: HMEventTrigger) -> [Int]? {
        guard !trigger.events.isEmpty else { return nil }
        var out: [Int] = []
        for event in trigger.events {
            guard let c = (event as? HMCalendarEvent)?.fireDateComponents,
                  let h = c.hour, let m = c.minute else { return nil }
            out.append(h * 60 + m)
        }
        return out.sorted()
    }

    static func ownedTriggers(in home: HMHome) -> [ScheduledTrigger] {
        home.triggers.filter { $0.name.hasPrefix(namePrefix) }.map { trigger in
            let event = trigger as? HMEventTrigger
            let minutes = event.flatMap(calendarMinutes(of:)) ?? []
            let target = trigger.actionSets.lazy.compactMap(Self.target(of:)).first
            return ScheduledTrigger(
                id: trigger.uniqueIdentifier,
                name: trigger.name,
                serviceID: target?.serviceID,
                action: target?.action,
                weekday: event?.recurrences?.first?.weekday,
                minutes: minutes,
                isEnabled: trigger.isEnabled
            )
        }
        .sorted { $0.sortKey < $1.sortKey }
    }
}
