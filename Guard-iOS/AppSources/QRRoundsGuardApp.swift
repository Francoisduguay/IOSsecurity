import SwiftUI

/// The guard's iPhone app: pair once with the station, then scan the checkpoints of a round.
///
/// Every security decision is made in Core (`GuardController`, unit-tested). The app gives it the
/// camera, one GPS reading per scan, the Secure Enclave key (Face ID) and the network, and shows
/// what it says.
@main
struct QRRoundsGuardApp: App {
    @StateObject private var model = GuardModel()

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .onAppear {
                    model.start()
                }
        }
    }
}
