import SwiftUI

/// Local project inspection with user-initiated Xcode builds. Build output and
/// evidence stay on this Mac; Xcode may download dependencies and run project scripts.
@main
struct HealthScanApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: 680, minHeight: 520)
        }
        .windowStyle(.hiddenTitleBar)
    }
}
