import Combine
import Foundation
import CoreLocation
import QRRoundsCore

/// A position older than this is not used: it could come from before the guard moved.
private let maxPositionAge: TimeInterval = 30
/// No position after this long: the scan goes on without one.
private let positionTimeoutNanoseconds: UInt64 = 10_000_000_000

/// One GPS reading per scan, and nothing else: `requestLocation()` delivers one position and stops
/// (docs/privacy-gdpr.md, sections 2 and 10). The app never asks for "Always" and has no background
/// mode, so iOS can't give it the position outside a scan.
///
/// The permission ("While Using the App") is asked at the first scan, after the consent screen. The
/// position is read only if the guard accepted that screen and iOS allows it.
@MainActor
final class LocationReader: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var authorization = CLAuthorizationStatus.notDetermined
    /// "Precise Location" is off for the app: zones can't be checked.
    @Published private(set) var preciseLocationOff = false

    private let manager = CLLocationManager()
    private var readers: [(GeoFix?) -> Void] = []
    private var permissionWaiters: [() -> Void] = []
    private var timeout: Task<Void, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        authorization = manager.authorizationStatus
        preciseLocationOff = manager.accuracyAuthorization == .reducedAccuracy
    }

    var isAllowed: Bool {
        authorization == .authorizedWhenInUse || authorization == .authorizedAlways
    }

    /// Asks iOS for "While Using the App", then calls `done` when the guard has answered (at once if
    /// they answered before).
    func requestPermission(_ done: @escaping () -> Void) {
        guard manager.authorizationStatus == .notDetermined else {
            done()
            return
        }
        permissionWaiters.append(done)
        manager.requestWhenInUseAuthorization()
    }

    /// Reads the position once. Nil if location is not allowed, nothing came within 10 seconds, or the
    /// reading failed.
    func readOnce(_ done: @escaping (GeoFix?) -> Void) {
        guard isAllowed else {
            done(nil)
            return
        }
        readers.append(done)
        guard readers.count == 1 else {
            return
        }
        manager.requestLocation()
        timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: positionTimeoutNanoseconds)
            guard !Task.isCancelled else {
                return
            }
            self?.finish(with: nil)
        }
    }

    private func finish(with fix: GeoFix?) {
        timeout?.cancel()
        timeout = nil
        // Nothing more after this reading (it also cancels a request still running).
        manager.stopUpdatingLocation()
        let waiting = readers
        readers = []
        for reader in waiting {
            reader(fix)
        }
    }

    private func authorizationChanged(_ status: CLAuthorizationStatus, precise: Bool) {
        authorization = status
        preciseLocationOff = !precise
        guard status != .notDetermined else {
            return
        }
        let waiting = permissionWaiters
        permissionWaiters = []
        for waiter in waiting {
            waiter()
        }
    }

    // MARK: CLLocationManagerDelegate (called on the main thread: the manager was made there)

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let fix = locations.last.flatMap(Self.fix(from:))
        Task { @MainActor in
            self.finish(with: fix)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            self.finish(with: nil)
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        let precise = manager.accuracyAuthorization == .fullAccuracy
        Task { @MainActor in
            self.authorizationChanged(status, precise: precise)
        }
    }

    /// Core checks the values again at the station (`GeoFix.isPlausible`).
    private nonisolated static func fix(from location: CLLocation) -> GeoFix? {
        guard location.horizontalAccuracy >= 0, -location.timestamp.timeIntervalSinceNow <= maxPositionAge else {
            return nil
        }
        return GeoFix(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                      accuracyMeters: location.horizontalAccuracy)
    }
}
