import Foundation

/// The ways of a road cell, cut to its square and joined inside it, spec section 8.6.
enum RoadSquare {
    private static let keptTags: Set = ["class", "subclass", "oneway", "bicycle", "foot"]

    static func parse(_ data: Data, in square: MapSquare) throws -> [RoadWay] {
        var ways: [RoadWay] = []
        var lines: [[GridPoint]] = []
        for feature in try VectorTile.features(data, layer: "transportation") where feature.kind == .line {
            let way = RoadWay(id: feature.id, tags: feature.tags.filter { keptTags.contains($0.key) }, points: [])
            guard way.isUsable else { continue }
            for line in feature.parts.flatMap(cut) {
                ways.append(way)
                lines.append(line)
            }
        }
        for (i, line) in join(lines).enumerated() {
            ways[i].points = line.map(square.latLon)
        }
        return ways
    }

    /// The pieces of a line that lie in the square, ending where it crosses an edge.
    static func cut(_ line: [GridPoint]) -> [[GridPoint]] {
        var pieces: [[GridPoint]] = []
        var piece: [GridPoint] = []
        func finish() {
            if piece.count > 1 { pieces.append(piece) }
            piece = []
        }
        for (p, q) in zip(line, line.dropFirst()) {
            guard let (a, b) = clip(p, q), a != b else { continue }
            if piece.last != a {
                finish()
                piece = [a]
            }
            piece.append(b)
            if b != q { finish() }
        }
        finish()
        return pieces
    }

    /// The part of a segment inside the square, by the Liang-Barsky algorithm.
    private static func clip(_ p: GridPoint, _ q: GridPoint) -> (GridPoint, GridPoint)? {
        let side = GridPoint.squareSide
        let dx = q.x - p.x
        let dy = q.y - p.y
        var start = 0.0
        var end = 1.0
        for (direction, room) in [(-dx, p.x), (dx, side - p.x), (-dy, p.y), (dy, side - p.y)] {
            if direction == 0 {
                if room < 0 { return nil }
            } else {
                let t = Double(room) / Double(direction)
                if direction < 0 { start = max(start, t) } else { end = min(end, t) }
            }
        }
        guard start <= end else { return nil }
        func point(_ t: Double) -> GridPoint {
            GridPoint(x: Int((Double(p.x) + Double(dx) * t + 0.5).rounded(.down)), y: Int((Double(p.y) + Double(dy) * t + 0.5).rounded(.down)))
        }
        return (start == 0 ? p : point(start), end == 1 ? q : point(end))
    }

    /// Makes each line's end that lies on another line a point of that line, so that the two meet there.
    static func join(_ lines: [[GridPoint]]) -> [[GridPoint]] {
        let side = GridPoint.squareSide
        let reach = ProtocolConstants.roadJoinDistance
        let margin = Int(reach.rounded(.up))
        func bucket(_ value: Int) -> Int { value >> 6 }
        let ends = Set(lines.flatMap { [$0[0], $0[$0.count - 1]] }).filter { $0.x % side != 0 && $0.y % side != 0 }
        let buckets = Dictionary(grouping: ends) { GridPoint(x: bucket($0.x), y: bucket($0.y)) }

        return lines.map { line in
            let own = Set(line)
            var nearest: [GridPoint: (segment: Int, along: Double, distance: Double)] = [:]
            for (i, (p, q)) in zip(line, line.dropFirst()).enumerated() {
                let dx = Double(q.x - p.x)
                let dy = Double(q.y - p.y)
                for x in bucket(min(p.x, q.x) - margin)...bucket(max(p.x, q.x) + margin) {
                    for y in bucket(min(p.y, q.y) - margin)...bucket(max(p.y, q.y) + margin) {
                        for end in buckets[GridPoint(x: x, y: y)] ?? [] where !own.contains(end) {
                            let along = (Double(end.x - p.x) * dx + Double(end.y - p.y) * dy) / (dx * dx + dy * dy)
                            guard along > 0, along < 1 else { continue }
                            let distance = hypot(Double(p.x - end.x) + dx * along, Double(p.y - end.y) + dy * along)
                            if distance <= reach, distance < nearest[end]?.distance ?? .infinity {
                                nearest[end] = (i, along, distance)
                            }
                        }
                    }
                }
            }
            if nearest.isEmpty { return line }
            let added = Dictionary(grouping: nearest, by: \.value.segment)
            return line.indices.flatMap { i in
                [line[i]] + (added[i] ?? [])
                    .sorted { ($0.value.along, $0.key.x, $0.key.y) < ($1.value.along, $1.key.x, $1.key.y) }
                    .map(\.key)
            }
        }
    }
}
