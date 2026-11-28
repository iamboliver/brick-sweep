import SwiftData
import SwiftUI

@main
struct BrickSweepApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var navigator = AppNavigator()
    @State private var storeManager = StoreManager(startsAutomatically: !Self.hostingUnitTests)
    @State private var foregroundRefresh = ForegroundRefreshTrigger()

    var body: some Scene {
        WindowGroup {
            if Self.hostingUnitTests {
                EmptyView()
            } else {
                ContentView()
                    .environment(navigator)
                    .environment(storeManager)
                    .onChange(of: scenePhase) { _, phase in
                        if foregroundRefresh.shouldRefresh(after: phase) {
                            Task { await storeManager.refreshPurchaseStatus() }
                        }
                    }
            }
        }
        .modelContainer(for: [LegoSet.self, LegoPartInstance.self], inMemory: Self.storesInMemory)
    }

    /// UI tests start from an empty collection on every launch and leave the real one alone, and
    /// so does the app while it hosts the unit tests.
    private static var storesInMemory: Bool {
        #if DEBUG
        hostingUnitTests || ProcessInfo.processInfo.environment["BRICKSWEEP_UI_TEST"] == "1"
        #else
        false
        #endif
    }

    /// Unit tests run inside the app. While they do, it shows nothing and leaves the collection
    /// and StoreKit alone, so neither the tests nor their coverage depend on the simulator's data.
    private static var hostingUnitTests: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["BRICKSWEEP_UNIT_TEST"] == "1"
        #else
        false
        #endif
    }
}
