import Foundation

/// Distances on the Earth, for the zone check (see `ScanVerifier`, check 6).
public enum GeoDistance {
    /// Mean radius of the Earth (IUGG), in meters.
    public static let earthRadiusMeters = 6_371_008.8

    /// Great-circle distance between two positions, in meters, with the haversine formula
    /// (`h = sin²(Δlat/2) + cos(lat1)·cos(lat2)·sin²(Δlon/2)`, `distance = 2R·atan2(√h, √(1−h))`).
    ///
    /// The Earth is treated as a sphere: the error is under 0.5 %, much less than GPS accuracy at the
    /// size of a zone (5 m to 5 km). Returns nil for a position that can't exist on Earth, or NaN:
    /// such input has no distance, and the caller refuses the scan (fail secure).
    public static func meters(fromLatitude latitude1: Double, longitude longitude1: Double,
                              toLatitude latitude2: Double, longitude longitude2: Double) -> Double? {
        guard isOnEarth(latitude1, longitude1), isOnEarth(latitude2, longitude2) else {
            return nil
        }
        let radians = Double.pi / 180
        let sinHalfDeltaLatitude = sin((latitude2 - latitude1) * radians / 2)
        let sinHalfDeltaLongitude = sin((longitude2 - longitude1) * radians / 2)
        let h = sinHalfDeltaLatitude * sinHalfDeltaLatitude
            + cos(latitude1 * radians) * cos(latitude2 * radians) * sinHalfDeltaLongitude * sinHalfDeltaLongitude
        // In exact math h is between 0 and 1. With latitudes between -90 and 90 every term is >= 0,
        // but rounding can push h a hair above 1 for two points on opposite sides of the Earth, and
        // then √(1 − h) would be NaN. So h is capped at 1.
        let capped = min(h, 1)
        return 2 * earthRadiusMeters * atan2(capped.squareRoot(), (1 - capped).squareRoot())
    }

    /// False for NaN too: `contains` is false for NaN.
    private static func isOnEarth(_ latitude: Double, _ longitude: Double) -> Bool {
        (-90.0...90.0).contains(latitude) && (-180.0...180.0).contains(longitude)
    }
}

extension CheckpointZone {
    /// Distance from the zone's center to a GPS position, in meters (nil if it can't be computed).
    public func distanceMeters(to location: GeoFix) -> Double? {
        GeoDistance.meters(fromLatitude: latitude, longitude: longitude,
                           toLatitude: location.latitude, longitude: location.longitude)
    }
}
