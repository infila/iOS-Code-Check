import SwiftUI
import AppKit

/// Shared actions for startup preflight, unavailable builds, and retry prompts.
struct XcodeSetupView: View {
    @Environment(\.locale) private var locale
    private let storeURL = URL(string: "https://apps.apple.com/app/xcode/id497799835")!

    var body: some View {
        Group {
            Link(L10n.text("main.install_xcode"), destination: storeURL)
            Button(L10n.text("main.open_xcode")) {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode") {
                    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                } else {
                    NSWorkspace.shared.open(storeURL)
                }
            }
        }
    }
}
