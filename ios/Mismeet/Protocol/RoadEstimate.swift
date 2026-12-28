import Foundation

struct LatLon: Equatable, Hashable {
    var latitude: Double
    var longitude: Double
}

enum TravelMode: Equatable {
    case foot, bike, car

    init(speed: Double) {
        if speed >= ProtocolConstants.carSpeedFrom {
            self = .car
        } else if speed >= ProtocolConstants.bikeSpeedFrom {
            self = .bike
        } else {
            self = .foot
        }
    }
}

struct RoadWay: Equatable {
    var id: Int64
    var tags: [String: String]
    var points: [LatLon]

    private static let carWays: Set = ["motorway", "trunk", "primary", "secondary", "tertiary", "minor"]
    private static let bikeWays: Set = ["cycleway", "path", "track", "minor", "tertiary", "secondary", "primary"]
    private static let footWays = bikeWays.union(["footway", "pedestrian"])

    private var kind: String? { tags["class"] == "path" ? tags["subclass"] : tags["class"] }

    var isUsable: Bool { kind.map { Self.carWays.contains($0) || Self.footWays.contains($0) } ?? false }

    func allows(_ mode: TravelMode, forward: Bool) -> Bool {
        guard let kind else { return false }
        switch mode {
        case .car:
            guard Self.carWays.contains(kind) else { return false }
            switch tags["oneway"] {
            case "1": return forward
            case "-1": return !forward
            default: return true
            }
        case .bike:
            guard tags["bicycle"] != "no" else { return false }
            return Self.bikeWays.contains(kind)
                || (["footway", "pedestrian"].contains(kind) && ["yes", "designated"].contains(tags["bicycle"]))
        case .foot:
            return tags["foot"] != "no" && Self.footWays.contains(kind)
        }
    }
}

/// The ways of the loaded cells, joined where they share a grid point and across the cells' edges.
struct RoadNetwork {
    struct Segment {
        var way: RoadWay
        var from: LatLon
        var to: LatLon
        var forward: Bool
        var fromNode: GridPoint
        var toNode: GridPoint
    }

    let segments: [Segment]
    let leaving: [GridPoint: [Segment]]

    init(_ ways: [RoadWay]) {
        let lines = ways.map { way in way.points.map { GridPoint($0, zoom: ProtocolConstants.roadCellZoom) } }
        let joined = Self.joinedEnds(lines)
        var segments: [Segment] = []
        for (way, line) in zip(ways, lines) {
            let nodes = line.map { joined[$0] ?? $0 }
            for i in nodes.indices.dropFirst() where nodes[i - 1] != nodes[i] {
                let (a, b) = (way.points[i - 1], way.points[i])
                segments.append(Segment(way: way, from: a, to: b, forward: true, fromNode: nodes[i - 1], toNode: nodes[i]))
                segments.append(Segment(way: way, from: b, to: a, forward: false, fromNode: nodes[i], toNode: nodes[i - 1]))
            }
        }
        self.segments = segments
        leaving = Dictionary(grouping: segments, by: \.fromNode)
    }

    /// The line ends that lie close together on one edge of the cells, each with the node it joins.
    private static func joinedEnds(_ lines: [[GridPoint]]) -> [GridPoint: GridPoint] {
        let side = GridPoint.squareSide
        let ends = Set(lines.flatMap { [$0.first, $0.last].compactMap { $0 } })
        var joined: [GridPoint: GridPoint] = [:]
        let vertical = ends.filter { $0.x % side == 0 }.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        for (a, b) in zip(vertical, vertical.dropFirst()) where a.x == b.x && b.y - a.y <= ProtocolConstants.roadEdgeJoinDistance {
            joined[b] = joined[a] ?? a
        }
        let horizontal = ends.filter { $0.y % side == 0 && $0.x % side != 0 }.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        for (a, b) in zip(horizontal, horizontal.dropFirst()) where a.y == b.y && b.x - a.x <= ProtocolConstants.roadEdgeJoinDistance {
            joined[b] = joined[a] ?? a
        }
        return joined
    }
}

enum EstimateResult: Equatable {
    case estimate(mode: TravelMode, path: [LatLon], point: LatLon)
    case needsCell(MapSquare)
    case none
}

/// Spec section 8.6. A cell that is neither loaded nor unavailable comes back as `.needsCell`;
/// the caller loads it and asks again, and counts the loads against the limit per estimate.
enum RoadEstimator {
    private static let maxSteps = 10_000

    static func estimate(fix: LatLon, speed: Double?, heading: Int?, ageSeconds: Int64, network: RoadNetwork,
                         loaded: Set<MapSquare>, unavailable: Set<MapSquare> = []) -> EstimateResult {
        guard let speed, let heading, speed >= ProtocolConstants.estimateMinSpeed,
              ageSeconds <= ProtocolConstants.estimateMaxFixAgeSeconds else { return .none }
        let length = speed * Double(min(max(ageSeconds, 0), ProtocolConstants.estimateSpanSeconds))
        guard length > 0 else { return .none }
        let mode = TravelMode(speed: speed)
        let plane = Plane(origin: fix)
        if let missing = startCells(plane).first(where: { !loaded.contains($0) && !unavailable.contains($0) }) {
            return .needsCell(missing)
        }

        var start: (segment: RoadNetwork.Segment, snap: (x: Double, y: Double), distance: Double, turn: Double)?
        for segment in network.segments where segment.way.allows(mode, forward: segment.forward) {
            let turn = angle(plane.bearing(segment.from, segment.to), Double(heading))
            guard turn <= ProtocolConstants.roadSnapBearingDegrees else { continue }
            let snap = plane.closest(segment.from, segment.to)
            let distance = hypot(snap.x, snap.y)
            guard distance <= ProtocolConstants.roadSnapMetres else { continue }
            if let best = start {
                if distance != best.distance {
                    if distance > best.distance { continue }
                } else if turn != best.turn {
                    if turn > best.turn { continue }
                } else if segment.way.id >= best.segment.way.id {
                    continue
                }
            }
            start = (segment, snap, distance, turn)
        }
        guard let start else { return .none }

        var segment = start.segment
        var position = start.snap
        var remaining = length
        var path = [plane.point(position.x, position.y)]
        for _ in 0..<maxSteps {
            let end = plane.xy(segment.to)
            let left = hypot(end.x - position.x, end.y - position.y)
            if remaining <= left {
                let t = remaining / left
                let stop = plane.point(position.x + (end.x - position.x) * t, position.y + (end.y - position.y) * t)
                return .estimate(mode: mode, path: path + [stop], point: stop)
            }
            remaining -= left
            position = end
            path.append(segment.to)
            let missing = MapSquare.roadCells(at: GridPoint(segment.to, zoom: ProtocolConstants.roadCellZoom)).filter { !loaded.contains($0) }
            if let cell = missing.first {
                return missing.contains(where: unavailable.contains) ? .estimate(mode: mode, path: path, point: segment.to) : .needsCell(cell)
            }
            let bearing = plane.bearing(segment.from, segment.to)
            let current = segment
            var next: (segment: RoadNetwork.Segment, turn: Double)?
            for candidate in network.leaving[current.toNode] ?? [] {
                guard candidate.way.allows(mode, forward: candidate.forward), candidate.toNode != current.fromNode else { continue }
                let turn = angle(plane.bearing(candidate.from, candidate.to), bearing)
                if let best = next, !isBetter(candidate, turn, than: best, continuing: current.way.id) { continue }
                next = (candidate, turn)
            }
            guard let next else { return .estimate(mode: mode, path: path, point: current.to) }
            segment = next.segment
        }
        return .estimate(mode: mode, path: path, point: path[path.count - 1])
    }

    /// The cells of the fix and of the points one snap distance north, south, east and west of it.
    static func startCells(_ fix: LatLon) -> [MapSquare] {
        startCells(Plane(origin: fix))
    }

    private static func startCells(_ plane: Plane) -> [MapSquare] {
        let d = ProtocolConstants.roadSnapMetres
        var cells: [MapSquare] = []
        for (x, y) in [(0.0, 0.0), (0, d), (0, -d), (d, 0), (-d, 0)] {
            let cell = MapSquare(plane.point(x, y), zoom: ProtocolConstants.roadCellZoom)
            if !cells.contains(cell) { cells.append(cell) }
        }
        return cells
    }

    private static func isBetter(_ candidate: RoadNetwork.Segment, _ turn: Double,
                                 than best: (segment: RoadNetwork.Segment, turn: Double), continuing wayId: Int64) -> Bool {
        if turn != best.turn { return turn < best.turn }
        let same = candidate.way.id == wayId
        if same != (best.segment.way.id == wayId) { return same }
        return candidate.way.id < best.segment.way.id
    }

    private static func angle(_ a: Double, _ b: Double) -> Double {
        abs((a - b + 540).truncatingRemainder(dividingBy: 360) - 180)
    }

    private struct Plane {
        static let metresPerLat = 110_574.0
        let origin: LatLon
        let metresPerLon: Double

        init(origin: LatLon) {
            self.origin = origin
            metresPerLon = cos(origin.latitude * .pi / 180) * 111_320
        }

        func xy(_ point: LatLon) -> (x: Double, y: Double) {
            ((point.longitude - origin.longitude) * metresPerLon, (point.latitude - origin.latitude) * Self.metresPerLat)
        }

        func point(_ x: Double, _ y: Double) -> LatLon {
            LatLon(latitude: origin.latitude + y / Self.metresPerLat, longitude: origin.longitude + x / metresPerLon)
        }

        func bearing(_ from: LatLon, _ to: LatLon) -> Double {
            let a = xy(from)
            let b = xy(to)
            return (atan2(b.x - a.x, b.y - a.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        }

        /// The point of the segment closest to the origin, which is the fix.
        func closest(_ from: LatLon, _ to: LatLon) -> (x: Double, y: Double) {
            let a = xy(from)
            let b = xy(to)
            let dx = b.x - a.x
            let dy = b.y - a.y
            let t = min(max((-a.x * dx - a.y * dy) / (dx * dx + dy * dy), 0), 1)
            return (a.x + dx * t, a.y + dy * t)
        }
    }
}
