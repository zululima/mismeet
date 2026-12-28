import XCTest
@testable import Mismeet

final class PlaceNameTests: XCTestCase {
    // University of Helsinki's Kumpula campus, 85 m from the west edge of the square 11/1166/592.
    private let campus = LatLon(latitude: 60.2045, longitude: 24.9625)
    private var metresPerLon: Double { cos(campus.latitude * .pi / 180) * 111_320 }

    private func place(_ id: Int64, _ place: String, _ name: String, _ x: Double, _ y: Double) -> Place {
        Place(id: id, place: place, name: name,
              point: LatLon(latitude: campus.latitude + y / 110_574, longitude: campus.longitude + x / metresPerLon))
    }

    func testCellsReachFiveKilometresWithTheirSquares() {
        XCTAssertEqual(PlaceNames.cells(around: campus), [MapSquare(zoom: 11, x: 1165, y: 592), MapSquare(zoom: 11, x: 1166, y: 592)])
        XCTAssertEqual(PlaceNames.cells(around: LatLon(latitude: 69.9, longitude: 27)), [
            MapSquare(zoom: 11, x: 1177, y: 459), MapSquare(zoom: 11, x: 1177, y: 460),
        ])
        XCTAssertEqual(PlaceNames.cells(around: LatLon(latitude: -33.87, longitude: 151.21)), [MapSquare(zoom: 11, x: 1884, y: 1228)])
    }

    func testACellIsLoadedAsItsFourSquares() {
        XCTAssertEqual(PlaceNames.squares(of: MapSquare(zoom: 11, x: 1166, y: 592)), [
            MapSquare(zoom: 12, x: 2332, y: 1184), MapSquare(zoom: 12, x: 2333, y: 1184),
            MapSquare(zoom: 12, x: 2332, y: 1185), MapSquare(zoom: 12, x: 2333, y: 1185),
        ])
    }

    func testParseKeepsNamedPlaces() throws {
        let places = try PlaceNames.parse(TestSquare.data, in: MapSquare(zoom: 12, x: 2331, y: 1184))
        XCTAssertEqual(places.map(\.id), [421])
        XCTAssertEqual(places.first?.place, "suburb")
        XCTAssertEqual(places.first?.name, "Käpylä")
        XCTAssertEqual(places.first?.point.latitude ?? 0, 60.2179907, accuracy: 1e-6)
        XCTAssertEqual(places.first?.point.longitude ?? 0, 24.8950195, accuracy: 1e-6)
    }

    func testNamesTheDistrictRatherThanTheCity() {
        let places = [
            place(1, "city", "Helsinki", 300, 0),
            place(2, "suburb", "Kumpula", 0, 800),
            place(3, "neighbourhood", "Kumpulan kampus", 0, 90),
        ]
        XCTAssertEqual(PlaceNames.name(at: campus, places: places), "Kumpula")
    }

    func testTownAndVillageCountAsDistricts() {
        XCTAssertEqual(PlaceNames.name(at: campus, places: [place(1, "suburb", "Far", 2_000, 0), place(2, "town", "Near", 0, -1_500)]), "Near")
        XCTAssertEqual(PlaceNames.name(at: campus, places: [place(1, "village", "Kylä", 4_900, 0), place(2, "city", "Kaupunki", 100, 0)]), "Kylä")
    }

    func testFallsBackToTheCityAndThenToNothing() {
        XCTAssertEqual(PlaceNames.name(at: campus, places: [place(1, "suburb", "Far", 5_100, 0), place(2, "city", "Helsinki", 0, 3_000)]), "Helsinki")
        XCTAssertNil(PlaceNames.name(at: campus, places: [place(1, "suburb", "Far", 5_100, 0), place(2, "city", "Helsinki", 0, -5_100)]))
        XCTAssertNil(PlaceNames.name(at: campus, places: []))
    }

    func testTieGoesToTheLowerId() {
        XCTAssertEqual(PlaceNames.name(at: campus, places: [place(7, "suburb", "East", 1_000, 0), place(5, "suburb", "West", -1_000, 0)]), "West")
    }

    func testKumpulaCampusFromOpenStreetMap() {
        let places = [
            Place(id: 1, place: "suburb", name: "Kumpula", point: LatLon(latitude: 60.2093602, longitude: 24.9646243)),
            Place(id: 2, place: "suburb", name: "Toukola", point: LatLon(latitude: 60.2084442, longitude: 24.9721468)),
            Place(id: 3, place: "suburb", name: "Hermanni", point: LatLon(latitude: 60.1967824, longitude: 24.9672281)),
            Place(id: 4, place: "suburb", name: "Vallila", point: LatLon(latitude: 60.1944516, longitude: 24.9564189)),
            Place(id: 5, place: "city", name: "Helsinki", point: LatLon(latitude: 60.1674, longitude: 24.9426)),
        ]
        XCTAssertEqual(PlaceNames.name(at: campus, places: places), "Kumpula")
    }
}
