import XCTest
import QRRoundsCore

/// The haversine distance used by the zone check. Made-up coordinates only.
final class GeoDistanceTests: XCTestCase {
    private let radius = GeoDistance.earthRadiusMeters

    private func distance(_ latitude1: Double, _ longitude1: Double,
                          _ latitude2: Double, _ longitude2: Double) -> Double? {
        GeoDistance.meters(fromLatitude: latitude1, longitude: longitude1, toLatitude: latitude2, longitude: longitude2)
    }

    func testSamePointIsZero() throws {
        XCTAssertEqual(try XCTUnwrap(distance(45.0, 5.0, 45.0, 5.0)), 0)
        XCTAssertEqual(try XCTUnwrap(distance(90.0, 0.0, 90.0, 123.0)), 0, accuracy: 1e-6) // the pole
    }

    /// One degree along a meridian, or along the equator, is R·π/180 (about 111 km).
    func testKnownDistances() throws {
        let oneDegree = radius * .pi / 180
        XCTAssertEqual(try XCTUnwrap(distance(0, 0, 1, 0)), oneDegree, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(distance(0, 0, 0, 1)), oneDegree, accuracy: 0.001)
        // At 60° north, a degree of longitude is about half as long.
        XCTAssertEqual(try XCTUnwrap(distance(60, 0, 60, 1)), 55_597.01, accuracy: 0.01)
    }

    func testDistanceIsSymmetric() throws {
        XCTAssertEqual(try XCTUnwrap(distance(45.0, 5.0, 45.01, 5.02)), try XCTUnwrap(distance(45.01, 5.02, 45.0, 5.0)),
                       accuracy: 1e-9)
    }

    /// Two points a few meters apart on each side of the 180° meridian are close, not 40,000 km apart.
    func testDistanceAcrossThe180thMeridian() throws {
        XCTAssertEqual(try XCTUnwrap(distance(0, 179.9995, 0, -179.9995)), 111.195, accuracy: 0.001)
    }

    /// A point `d` meters due north is `d` meters away (the zone tests build positions this way).
    func testPointsDueNorthAreAtTheRightDistance() throws {
        for meters in [5.0, 100.0, 1_250.0, 5_000.0] {
            let latitude = 45.0 + meters / radius * 180 / .pi
            XCTAssertEqual(try XCTUnwrap(distance(45.0, 5.0, latitude, 5.0)), meters, accuracy: 1e-6)
        }
    }

    /// Rounding: for points on opposite sides of the Earth, h can come out a hair above 1. Without the
    /// cap, √(1 − h) would be NaN. Every distance must be a number close to half the Earth's circumference.
    func testOppositePointsGiveHalfTheCircumference() {
        var checked = 0
        for tenths in -899...899 {
            for longitude in [-170.0, -95.0, -3.0, 0.0, 7.0, 33.0, 120.0] {
                let latitude = Double(tenths) / 10
                let opposite = longitude <= 0 ? longitude + 180 : longitude - 180
                guard let meters = distance(latitude, longitude, -latitude, opposite) else {
                    return XCTFail("No distance for \(latitude), \(longitude)")
                }
                XCTAssertEqual(meters, .pi * radius, accuracy: 1, "\(latitude), \(longitude)")
                checked += 1
            }
        }
        XCTAssertEqual(checked, 12_593)
    }

    /// NaN, infinity and positions off the Earth have no distance: the caller must refuse them.
    func testImpossiblePositionsHaveNoDistance() {
        XCTAssertNil(distance(.nan, 5.0, 45.0, 5.0))
        XCTAssertNil(distance(45.0, .nan, 45.0, 5.0))
        XCTAssertNil(distance(45.0, 5.0, .infinity, 5.0))
        XCTAssertNil(distance(45.0, 5.0, 45.0, -.infinity))
        XCTAssertNil(distance(90.5, 5.0, 45.0, 5.0))
        XCTAssertNil(distance(45.0, 5.0, -91.0, 5.0))
        XCTAssertNil(distance(45.0, 181.0, 45.0, 5.0))
        XCTAssertNil(distance(45.0, 5.0, 45.0, -180.5))
    }

    func testZoneDistanceToAPosition() throws {
        let zone = try CheckpointZone(latitude: 45.0, longitude: 5.0, radiusMeters: 50)
        let fix = GeoFix(latitude: 45.001, longitude: 5.0, accuracyMeters: 8)
        XCTAssertEqual(try XCTUnwrap(zone.distanceMeters(to: fix)), try XCTUnwrap(distance(45.0, 5.0, 45.001, 5.0)))
        XCTAssertNil(zone.distanceMeters(to: GeoFix(latitude: .nan, longitude: 5.0, accuracyMeters: 8)))
    }
}
