import XCTest
@testable import Mismeet

final class RoadEstimateTests: XCTestCase {
    // The middle of the square 14/9326/4742, about 600 m from each of its edges.
    private let origin = LatLon(latitude: 60.16884, longitude: 24.92798)
    private let home = MapSquare(zoom: 14, x: 9326, y: 4742)
    private var metresPerLon: Double { cos(origin.latitude * .pi / 180) * 111_320 }

    private func at(_ x: Double, _ y: Double) -> LatLon {
        LatLon(latitude: origin.latitude + y / 110_574, longitude: origin.longitude + x / metresPerLon)
    }

    private func way(_ id: Int64, _ points: [(Double, Double)], tags: [String: String] = ["class": "minor"]) -> RoadWay {
        RoadWay(id: id, tags: tags, points: points.map { at($0.0, $0.1) })
    }

    private func estimate(_ ways: [RoadWay], _ speed: Double?, _ heading: Int?, _ age: Int64, fix: LatLon? = nil,
                          loaded: Set<MapSquare>? = nil, unavailable: Set<MapSquare> = []) -> EstimateResult {
        let fix = fix ?? at(0, 5)
        let cells = loaded ?? Set(ways.flatMap(\.points).flatMap { MapSquare.roadCells(at: GridPoint($0, zoom: 14)) } + RoadEstimator.startCells(fix))
        return RoadEstimator.estimate(fix: fix, speed: speed, heading: heading, ageSeconds: age,
                                      network: RoadNetwork(ways), loaded: cells, unavailable: unavailable)
    }

    private func assertNear(_ expected: LatLon, _ actual: LatLon?, file: StaticString = #filePath, line: UInt = #line) {
        guard let actual else { return XCTFail("no estimate", file: file, line: line) }
        let dx = (actual.longitude - expected.longitude) * metresPerLon
        let dy = (actual.latitude - expected.latitude) * 110_574
        XCTAssertLessThan(hypot(dx, dy), 1.0, file: file, line: line)
    }

    private func point(_ result: EstimateResult) -> LatLon? {
        if case .estimate(_, _, let point) = result { return point }
        return nil
    }

    func testModeFollowsSpeed() {
        XCTAssertEqual(TravelMode(speed: 1.0), .foot)
        XCTAssertEqual(TravelMode(speed: 2.49), .foot)
        XCTAssertEqual(TravelMode(speed: 2.5), .bike)
        XCTAssertEqual(TravelMode(speed: 8.49), .bike)
        XCTAssertEqual(TravelMode(speed: 8.5), .car)
    }

    func testNoEstimateWhenSlowWithoutHeadingOrOld() {
        let road = [way(1, [(-100, 0), (2000, 0)])]
        XCTAssertEqual(estimate(road, 0.9, 90, 60), .none)
        XCTAssertEqual(estimate(road, 10, nil, 60), .none)
        XCTAssertEqual(estimate(road, nil, 90, 60), .none)
        XCTAssertEqual(estimate(road, 10, 90, 901), .none)
    }

    func testFollowsStraightRoad() {
        guard case .estimate(let mode, let path, let point) = estimate([way(1, [(-100, 0), (2000, 0)])], 10, 90, 60) else {
            return XCTFail("no estimate")
        }
        XCTAssertEqual(mode, .car)
        assertNear(at(0, 0), path.first)
        assertNear(at(600, 0), point)
    }

    func testSpanStopsAtFiveMinutes() {
        assertNear(at(1500, 0), point(estimate([way(1, [(-100, 0), (2000, 0)])], 5, 90, 600)))
    }

    func testNoEstimateWhenHeadingPointsAwayFromEveryRoad() {
        XCTAssertEqual(estimate([way(1, [(-100, 0), (2000, 0)])], 10, 0, 60), .none)
    }

    func testTakesTheLeastTurnAtAJunction() {
        let ways = [
            way(1, [(-100, 0), (300, 0)]),
            way(2, [(300, 0), (300, -300)]),
            way(3, [(300, 0), (600, 100)]),
        ]
        let along = 300 / hypot(300.0, 100.0)
        assertNear(at(300 + 300 * along, 100 * along), point(estimate(ways, 10, 90, 60)))
    }

    func testStopsAtADeadEnd() {
        assertNear(at(200, 0), point(estimate([way(1, [(-100, 0), (200, 0)])], 10, 90, 60)))
    }

    func testCarKeepsToOneway() {
        let oneway = [way(1, [(500, 0), (-100, 0)], tags: ["class": "minor", "oneway": "1"])]
        XCTAssertEqual(estimate(oneway, 10, 90, 60), .none)
        assertNear(at(300, 0), point(estimate(oneway, 5, 90, 60)))
        let against = [way(1, [(500, 0), (-100, 0)], tags: ["class": "minor", "oneway": "-1"])]
        assertNear(at(500, 0), point(estimate(against, 10, 90, 60)))
        XCTAssertEqual(estimate(against, 10, 270, 60), .none)
    }

    func testBikeUsesCycleTracksButNotMotorways() {
        XCTAssertEqual(estimate([way(1, [(-100, 0), (2000, 0)], tags: ["class": "motorway"])], 5, 90, 60), .none)
        XCTAssertEqual(estimate([way(1, [(-100, 0), (2000, 0)], tags: ["class": "path", "subclass": "footway"])], 5, 90, 60), .none)
        let shared = [way(1, [(-100, 0), (2000, 0)], tags: ["class": "path", "subclass": "footway", "bicycle": "designated"])]
        assertNear(at(300, 0), point(estimate(shared, 5, 90, 60)))
    }

    /// A road to the east edge of the home square and one from `gap` grid points south of there onwards.
    private func acrossTheEdge(gap: Int) -> [RoadWay] {
        let end = home.latLon(GridPoint(x: 4096, y: 2048))
        let start = home.latLon(GridPoint(x: 4096, y: 2048 + gap))
        return [
            RoadWay(id: 1, tags: ["class": "minor"], points: [at(-100, 0), end]),
            RoadWay(id: 2, tags: ["class": "minor"], points: [start, at(1500, 0)]),
        ]
    }

    func testAsksForTheNextCellAndStopsWhenItIsUnavailable() {
        let next = MapSquare(zoom: 14, x: 9327, y: 4742)
        XCTAssertEqual(estimate(acrossTheEdge(gap: 0), 20, 90, 60, loaded: [home]), .needsCell(next))
        let stopped = estimate(acrossTheEdge(gap: 0), 20, 90, 60, loaded: [home], unavailable: [next])
        assertNear(home.latLon(GridPoint(x: 4096, y: 2048)), point(stopped))
    }

    func testJoinsRoadsAcrossAnEdge() {
        assertNear(at(1200, 0), point(estimate(acrossTheEdge(gap: 3), 20, 90, 60)))
        assertNear(home.latLon(GridPoint(x: 4096, y: 2048)), point(estimate(acrossTheEdge(gap: 4), 20, 90, 60)))
    }

    func testSquaresOfAPosition() {
        XCTAssertEqual(MapSquare(origin, zoom: 14), home)
        XCTAssertEqual(MapSquare(LatLon(latitude: -33.87, longitude: 151.21), zoom: 14), MapSquare(zoom: 14, x: 15073, y: 9831))
        XCTAssertEqual(MapSquare(LatLon(latitude: 90, longitude: 180), zoom: 14), MapSquare(zoom: 14, x: 16383, y: 0))
        let point = GridPoint(x: 38_201_721, y: 19_426_720)
        XCTAssertEqual(GridPoint(point.latLon(zoom: 14), zoom: 14), point)
        XCTAssertEqual(MapSquare.roadCells(at: point), [MapSquare(zoom: 14, x: 9326, y: 4742)])
        XCTAssertEqual(MapSquare.roadCells(at: GridPoint(x: 9327 * 4096, y: 4742 * 4096)), [
            MapSquare(zoom: 14, x: 9326, y: 4741), MapSquare(zoom: 14, x: 9327, y: 4741),
            MapSquare(zoom: 14, x: 9326, y: 4742), MapSquare(zoom: 14, x: 9327, y: 4742),
        ])
    }

    func testAddressOfASquare() {
        let document = Data(#"{"tilejson":"3.0.0","tiles":["https://tiles.openfreemap.org/planet/1_pt/{z}/{x}/{y}.pbf"]}"#.utf8)
        let template = MapSquare.template(document)
        XCTAssertEqual(template.flatMap { home.address($0) }?.absoluteString, "https://tiles.openfreemap.org/planet/1_pt/14/9326/4742.pbf")
        XCTAssertNil(MapSquare.template(Data("{}".utf8)))
    }

    func testCutsALineToTheSquare() {
        let line = [(-100, 50), (100, 150), (100, 5000), (300, 5000), (300, 4000)].map { GridPoint(x: $0.0, y: $0.1) }
        XCTAssertEqual(RoadSquare.cut(line), [
            [GridPoint(x: 0, y: 100), GridPoint(x: 100, y: 150), GridPoint(x: 100, y: 4096)],
            [GridPoint(x: 300, y: 4096), GridPoint(x: 300, y: 4000)],
        ])
        XCTAssertEqual(RoadSquare.cut([GridPoint(x: -10, y: 0), GridPoint(x: -10, y: 4096)]), [])
    }

    func testJoinsAnEndToTheLineItLiesOn() {
        let road = [GridPoint(x: 0, y: 1000), GridPoint(x: 2000, y: 1000)]
        let near = [GridPoint(x: 500, y: 1500), GridPoint(x: 500, y: 1002)]
        let far = [GridPoint(x: 700, y: 1500), GridPoint(x: 700, y: 1003)]
        XCTAssertEqual(RoadSquare.join([road, near, far]), [[road[0], near[1], road[1]], near, far])
    }

    func testParsesTheRoadsOfASquare() throws {
        let ways = try RoadSquare.parse(TestSquare.data, in: home)
        XCTAssertEqual(ways, [
            RoadWay(id: 4212, tags: ["class": "path", "subclass": "cycleway", "foot": "designated"], points: [
                home.latLon(GridPoint(x: 3000, y: 2000)), home.latLon(GridPoint(x: 3500, y: 2001)),
                home.latLon(GridPoint(x: 4000, y: 2000)), home.latLon(GridPoint(x: 4096, y: 2048)),
            ]),
            RoadWay(id: 4312, tags: ["class": "minor", "oneway": "-1"], points: [
                home.latLon(GridPoint(x: 3500, y: 2500)), home.latLon(GridPoint(x: 3500, y: 2001)),
            ]),
        ])
    }

    func testUnreadableSquaresThrowOrReadWithoutCrashing() {
        XCTAssertThrowsError(try RoadSquare.parse(Data("<html>".utf8), in: home))
        XCTAssertThrowsError(try RoadSquare.parse(TestSquare.data.dropLast(), in: home))
        XCTAssertEqual(try RoadSquare.parse(Data(), in: home), [])
        for i in TestSquare.data.indices {
            for bit in 0..<8 {
                var data = TestSquare.data
                data[i] ^= 1 << bit
                _ = try? RoadSquare.parse(data, in: home)
            }
        }
    }
}

/// A square with, in `transportation`, a cycleway across the east edge, a road that ends one grid point
/// from it, a service road and a pedestrian area, and in `place` a named suburb and a nameless village.
enum TestSquare {
    static let data = Data(base64Encoded: """
        Gi94AgoFd2F0ZXISEggBEgIAABgDIggJAAASEgAAEhoFY2xhc3MiBgoEbGFrZSiAIBqBAngCCg50cmFuc3BvcnRhdGlvbhIoCPQgEgoAAAEBAg
        IDAwQEGAIiFQnwLqAfEtAPAIADwAEJt0KXHwpkABIWCNghEgQABQUGGAIiCQnYNognCgDlBxIRCLwiEgIABxgCIgYJAAAKFBQSFQihIxIEAAAB
        CBgDIggJAAASFAAAFBoFY2xhc3MaCHN1YmNsYXNzGgRmb290GgVsYXllchoFd2lkdGgaBm9uZXdheSIGCgRwYXRoIgoKCGN5Y2xld2F5IgwKCm
        Rlc2lnbmF0ZWQiAjACIgUVAAAgQCIHCgVtaW5vciICMAEiCQoHc2VydmljZSIMCgpwZWRlc3RyaWFuKIAgGmp4AgoFcGxhY2USFAilAxIGAAAB
        AQICGAEiBQmAEIAgEg4IrwMSAgADGAEiAwkKChoFY2xhc3MaBG5hbWUaBHJhbmsiCAoGc3VidXJiIgoKCEvDpHB5bMOkIgIwGCIJCgd2aWxsYW
        dlKIAg
        """, options: .ignoreUnknownCharacters)!
}
