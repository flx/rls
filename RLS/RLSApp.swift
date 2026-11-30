import SwiftUI

@main
struct RLSApp: App {
    @State private var store = HomeStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(store)
        }
    }
}
