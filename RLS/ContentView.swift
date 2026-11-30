import HomeKit
import SwiftUI

struct ContentView: View {
    @Environment(HomeStore.self) private var store
    @AppStorage("selectedServiceID") private var selectedServiceID = ""

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Outlets")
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
            List {
                if let selected = selectedService {
                    Section("Selected") {
                        Text("\(selected.accessoryName) › \(selected.serviceName)")
                            .font(.headline)
                    }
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
                        Text(home.name + (home.isPrimary ? " (primary)" : ""))
                    } footer: {
                        Text(home.hubState)
                    }
                }
            }
        }
    }

    private var selectedService: PowerService? {
        UUID(uuidString: selectedServiceID).flatMap(store.service(id:))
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
                    if let detail = [service.manufacturer, service.model].compactMap({ $0 }).joined(separator: " ").nilIfEmpty {
                        Text(detail).font(.caption2).foregroundStyle(.tertiary)
                    }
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
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
