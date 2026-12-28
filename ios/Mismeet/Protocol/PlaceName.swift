import Foundation

struct Place: Equatable {
    var id: Int64
    var place: String
    var name: String
    var point: LatLon
}

enum PlaceNames {
    static let metresPerLat = 110_574.0

    static func metresPerLon(at latitude: Double) -> Double {
        cos(latitude * .pi / 180) * 111_320
    }

    /// The cells a name needs, whose squares hold the places up to one square beyond their edges.
    static func cells(around point: LatLon) -> [MapSquare] {
        let square = cos(point.latitude * .pi / 180) * 40_075_016.686 / Double(1 << ProtocolConstants.placeSquareZoom)
        let reach = max(ProtocolConstants.placeNameMetres - square, 0)
        let dLat = reach / metresPerLat
        let dLon = reach / metresPerLon(at: point.latitude)
        let zoom = ProtocolConstants.placeCellZoom
        let northWest = MapSquare(LatLon(latitude: point.latitude + dLat, longitude: point.longitude - dLon), zoom: zoom)
        let southEast = MapSquare(LatLon(latitude: point.latitude - dLat, longitude: point.longitude + dLon), zoom: zoom)
        return (northWest.y...southEast.y).flatMap { y in
            (northWest.x...southEast.x).map { MapSquare(zoom: zoom, x: $0, y: y) }
        }
    }

    /// The four squares a place cell is loaded as.
    static func squares(of cell: MapSquare) -> [MapSquare] {
        [(0, 0), (1, 0), (0, 1), (1, 1)].map { MapSquare(zoom: cell.zoom + 1, x: cell.x * 2 + $0.0, y: cell.y * 2 + $0.1) }
    }

    static func parse(_ data: Data, in square: MapSquare) throws -> [Place] {
        try VectorTile.features(data, layer: "place").compactMap { feature in
            guard feature.kind == .point, let place = feature.tags["class"], let name = feature.tags["name"],
                  let point = feature.parts.first?.first else { return nil }
            return Place(id: feature.id, place: place, name: name, point: square.latLon(point))
        }
    }

    /// The name of a position from the places of the cells around it, nil when none is near.
    static func name(at point: LatLon, places: [Place]) -> String? {
        let metresPerLon = metresPerLon(at: point.latitude)
        func distance(_ place: Place) -> Double {
            hypot((place.point.longitude - point.longitude) * metresPerLon, (place.point.latitude - point.latitude) * metresPerLat)
        }
        func nearest(_ kinds: Set<String>) -> Place? {
            let near: [(place: Place, metres: Double)] = places
                .filter { kinds.contains($0.place) }
                .map { ($0, distance($0)) }
                .filter { $0.metres <= ProtocolConstants.placeNameMetres }
            return near.min { a, b in a.metres != b.metres ? a.metres < b.metres : a.place.id < b.place.id }?.place
        }
        return (nearest(["suburb", "town", "village"]) ?? nearest(["city"]))?.name
    }
}
