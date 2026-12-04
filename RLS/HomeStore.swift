import Foundation
import HomeKit
import Observation
import UIKit

/// A switchable power service (outlet or switch) on some accessory.
struct PowerService: Identifiable, Hashable {
    let id: UUID              // HMService.uniqueIdentifier
    let homeID: UUID
    let accessoryName: String
    let serviceName: String
    let roomName: String
    let kind: Kind
    let manufacturer: String?
    let model: String?
    let isReachable: Bool
    let isOn: Bool?           // cached value; nil if never read

    enum Kind: String {
        case outlet = "Outlet"
        case `switch` = "Switch"
    }
}

struct HomeSummary: Identifiable, Hashable {
    let id: UUID
    let name: String
    let isPrimary: Bool
    let hubState: String
    let services: [PowerService]
    let triggers: [ScheduledTrigger]
}

@MainActor
@Observable
final class HomeStore: NSObject {
    private(set) var homes: [HomeSummary] = []
    private(set) var authorization: HMHomeManagerAuthorizationStatus = []
    private(set) var hasLoaded = false
    /// Background create/remove jobs, keyed by outlet (service) ID.
    var jobs: [UUID: ScheduleJob] = [:]
    /// HomeKit only accepts changes from the frontmost app ("Missing background policy");
    /// jobs pause while this is false and resume when RLS is active again.
    private(set) var isAppActive = true

    @ObservationIgnored private let manager = HMHomeManager()
    @ObservationIgnored private var activeWaiters: [CheckedContinuation<Void, Never>] = []

    override init() {
        super.init()
        manager.delegate = self
        authorization = manager.authorizationStatus
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setAppActive(true) }
        }
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setAppActive(false) }
        }
    }

    /// Returns immediately while RLS is the active app; otherwise waits until it is.
    func waitUntilActive() async {
        guard !isAppActive else { return }
        await withCheckedContinuation { activeWaiters.append($0) }
    }

    private func setAppActive(_ active: Bool) {
        isAppActive = active
        guard active else { return }
        let waiters = activeWaiters
        activeWaiters = []
        waiters.forEach { $0.resume() }
    }

    func service(id: UUID) -> PowerService? {
        homes.lazy.flatMap(\.services).first { $0.id == id }
    }

    func home(id: UUID) -> HomeSummary? {
        homes.first { $0.id == id }
    }

    func lookup(_ serviceID: UUID) -> (HMHome, HMService)? {
        for home in manager.homes {
            for accessory in home.accessories {
                if let service = accessory.services.first(where: { $0.uniqueIdentifier == serviceID }) {
                    return (home, service)
                }
            }
        }
        return nil
    }

    /// Re-read power state from the accessories, then rebuild the list.
    func refreshValues() async {
        for home in manager.homes {
            for accessory in home.accessories {
                for service in accessory.services {
                    guard let power = Self.powerCharacteristic(of: service) else { continue }
                    try? await power.readValue()
                }
            }
        }
        rebuild()
    }

    func rebuild() {
        homes = manager.homes.map { home in
            let services = home.accessories.flatMap { accessory in
                accessory.services.compactMap { service -> PowerService? in
                    let kind: PowerService.Kind
                    switch service.serviceType {
                    case HMServiceTypeOutlet: kind = .outlet
                    case HMServiceTypeSwitch: kind = .switch
                    default: return nil
                    }
                    guard let power = Self.powerCharacteristic(of: service) else { return nil }
                    return PowerService(
                        id: service.uniqueIdentifier,
                        homeID: home.uniqueIdentifier,
                        accessoryName: accessory.name,
                        serviceName: service.name,
                        roomName: accessory.room?.name ?? "—",
                        kind: kind,
                        manufacturer: accessory.manufacturer,
                        model: accessory.model,
                        isReachable: accessory.isReachable,
                        isOn: power.value as? Bool
                    )
                }
            }
            .sorted { ($0.accessoryName, $0.serviceName) < ($1.accessoryName, $1.serviceName) }

            return HomeSummary(
                id: home.uniqueIdentifier,
                name: home.name,
                isPrimary: home.isPrimary,
                hubState: Self.describe(home.homeHubState),
                services: services,
                triggers: Self.ownedTriggers(in: home)
            )
        }
        hasLoaded = true
    }

    static func powerCharacteristic(of service: HMService) -> HMCharacteristic? {
        service.characteristics.first { $0.characteristicType == HMCharacteristicTypePowerState }
    }

    private static func describe(_ state: HMHomeHubState) -> String {
        switch state {
        case .connected: "Home hub connected"
        case .disconnected: "Home hub disconnected"
        case .notAvailable: "No home hub"
        @unknown default: "Home hub state unknown"
        }
    }
}

extension HomeStore: HMHomeManagerDelegate {
    nonisolated func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        MainActor.assumeIsolated {
            for home in manager.homes { home.delegate = self }
            rebuild()
            Task { await refreshValues() }
        }
    }

    nonisolated func homeManager(_ manager: HMHomeManager, didUpdate status: HMHomeManagerAuthorizationStatus) {
        MainActor.assumeIsolated {
            authorization = status
        }
    }
}

/// Keep the list in sync when automations or accessories change elsewhere (e.g. in the Home app).
extension HomeStore: HMHomeDelegate {
    nonisolated func home(_ home: HMHome, didAdd trigger: HMTrigger) { changed() }
    nonisolated func home(_ home: HMHome, didRemove trigger: HMTrigger) { changed() }
    nonisolated func home(_ home: HMHome, didUpdate trigger: HMTrigger) { changed() }
    nonisolated func home(_ home: HMHome, didUpdateNameFor trigger: HMTrigger) { changed() }
    nonisolated func home(_ home: HMHome, didAdd accessory: HMAccessory) { changed() }
    nonisolated func home(_ home: HMHome, didRemove accessory: HMAccessory) { changed() }
    nonisolated func homeDidUpdateName(_ home: HMHome) { changed() }

    private nonisolated func changed() {
        MainActor.assumeIsolated { rebuild() }
    }
}
