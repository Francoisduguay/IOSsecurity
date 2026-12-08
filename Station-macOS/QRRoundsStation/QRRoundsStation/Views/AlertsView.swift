import SwiftUI
import QRRoundsCore

/// The alerts, newest first: refused scans, rounds not completed in time, phones disconnected during
/// a round, failed pairings. Each is also in the log; dismissing one only removes it from this list.
struct AlertsView: View {
    @EnvironmentObject private var model: StationModel
    let station: StationController

    var body: some View {
        List {
            ForEach(station.alerts) { alert in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: Self.icon(for: alert.category))
                        .foregroundStyle(.red)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(alert.title)
                            .font(.headline)
                        Text(alert.message)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(alert.time.formatted(date: .abbreviated, time: .standard))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Dismiss") {
                        model.dismissAlert(alert.id)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .overlay {
            if station.alerts.isEmpty {
                ContentUnavailableView("No alerts", systemImage: "checkmark.shield",
                                       description: Text("Refused scans, rounds not completed in time, phones lost "
                                           + "during a round and failed pairings show here, and as notifications."))
            }
        }
        .navigationTitle("Alerts")
        .toolbar {
            Button("Dismiss all") {
                model.dismissAllAlerts()
            }
            .disabled(station.alerts.isEmpty)
        }
    }

    static func icon(for category: StationAlert.Category) -> String {
        switch category {
        case .refusedScan:
            return "xmark.octagon.fill"
        case .missedCheckpoints:
            return "clock.badge.exclamationmark"
        case .disconnection:
            return "wifi.exclamationmark"
        case .pairing:
            return "person.crop.circle.badge.xmark"
        }
    }
}
