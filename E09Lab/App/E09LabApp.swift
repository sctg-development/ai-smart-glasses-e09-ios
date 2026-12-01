import SwiftUI

/// Entry point of the E09 Lab app.
///
/// The app is a **research instrument**, not a product: it runs scripted experiments against EYEVUE E09 glasses
/// and writes JSON reports. See `docs/ARCHITECTURE.md` for the structure and `docs/EXPERIMENTS.md` for the
/// question behind each experiment.
@main
struct E09LabApp: App {
    /// All long-lived objects (Bluetooth, Wi-Fi, audio, log, experiments). Created once at launch.
    @State private var environment = LabEnvironment()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(environment)
        }
    }
}
