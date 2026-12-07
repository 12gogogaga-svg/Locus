import SwiftUI

@main
struct GlocApp: App {
    @StateObject private var engine = LocationEngine()
    @ObservedObject private var license = LicenseManager.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(engine)
                .environmentObject(license)
                .buttonStyle(PressStyle())
        }
    }
}
