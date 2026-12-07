import SwiftUI

/// QR Rounds Station: the supervisor's Mac.
///
/// One window. Closing it doesn't stop the station: the app keeps listening for phones until it
/// quits (QR Rounds Station › Quit).
@main
struct QRRoundsStationApp: App {
    @StateObject private var model = StationModel()

    var body: some Scene {
        Window("QR Rounds Station", id: "station") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 960, minHeight: 620)
                .onAppear {
                    model.start()
                }
        }
    }
}
