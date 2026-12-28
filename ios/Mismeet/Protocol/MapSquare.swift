import Foundation

/// A point of the Web Mercator grid of spec section 8.6, 4096 points to a square's side.
struct GridPoint: Hashable {
    static let squareSide = 4096
    private static let maxLatitude = 85.0511

    var x: Int
    var y: Int

    init(x: Int, y: Int) {
        self.x = x
        self.y = y
    }

    init(_ point: LatLon, zoom: Int) {
        let n = Self.width(zoom)
        let latitude = min(max(point.latitude, -Self.maxLatitude), Self.maxLatitude) * .pi / 180
        x = Self.held((point.longitude + 180) / 360 * n, n)
        y = Self.held((1 - asinh(tan(latitude)) / .pi) / 2 * n, n)
    }

    func latLon(zoom: Int) -> LatLon {
        let n = Self.width(zoom)
        return LatLon(latitude: atan(sinh(.pi * (1 - 2 * Double(y) / n))) * 180 / .pi, longitude: Double(x) / n * 360 - 180)
    }

    private static func width(_ zoom: Int) -> Double {
        Double((1 << zoom) * squareSide)
    }

    private static func held(_ value: Double, _ n: Double) -> Int {
        Int(min(max(value.rounded(), 0), n - 1))
    }
}

/// A vector map square of OpenFreeMap.
struct MapSquare: Hashable {
    var zoom: Int
    var x: Int
    var y: Int

    init(zoom: Int, x: Int, y: Int) {
        self.zoom = zoom
        self.x = x
        self.y = y
    }

    init(_ point: LatLon, zoom: Int) {
        let grid = GridPoint(point, zoom: zoom)
        self.init(zoom: zoom, x: grid.x / GridPoint.squareSide, y: grid.y / GridPoint.squareSide)
    }

    /// The squares of zoom 14 a grid point of that zoom lies in, more than one when it is on an edge.
    static func roadCells(at point: GridPoint) -> [MapSquare] {
        func indices(_ value: Int) -> ClosedRange<Int> {
            let index = value / GridPoint.squareSide
            return value % GridPoint.squareSide == 0 ? index - 1...index : index...index
        }
        return indices(point.y).flatMap { y in
            indices(point.x).map { MapSquare(zoom: ProtocolConstants.roadCellZoom, x: $0, y: y) }
        }
    }

    func latLon(_ point: GridPoint) -> LatLon {
        GridPoint(x: x * GridPoint.squareSide + point.x, y: y * GridPoint.squareSide + point.y).latLon(zoom: zoom)
    }

    /// The address of the square from the template of the TileJSON document, spec section 8.6.
    func address(_ template: String) -> URL? {
        URL(string: template.replacingOccurrences(of: "{z}", with: "\(zoom)")
            .replacingOccurrences(of: "{x}", with: "\(x)")
            .replacingOccurrences(of: "{y}", with: "\(y)"))
    }

    static func template(_ document: Data) -> String? {
        let root = (try? JSONSerialization.jsonObject(with: document)) as? [String: Any]
        return (root?["tiles"] as? [String])?.first
    }
}

/// A feature of a vector map square, its points relative to the square's north-west corner.
struct MapFeature: Equatable {
    enum Kind: UInt64 {
        case point = 1, line = 2
    }

    var id: Int64
    var kind: Kind
    var tags: [String: String]
    var parts: [[GridPoint]]
}

/// Reads one layer of a Mapbox Vector Tile. Anything unreadable throws, since it comes off the network.
enum VectorTile {
    struct Malformed: Error {}

    private static let extent = UInt64(GridPoint.squareSide)
    private static let maxCoordinate = 1 << 20

    static func features(_ data: Data, layer name: String) throws -> [MapFeature] {
        let bytes = [UInt8](data)
        for (field, value) in try fields(bytes, 0..<bytes.count) {
            guard field == 3, case .bytes(let range) = value else { continue }
            let layer = try fields(bytes, range)
            let isWanted = try layer.contains { field, value in
                guard field == 1, case .bytes(let range) = value else { return false }
                return try text(bytes, range) == name
            }
            if isWanted { return try features(bytes, layer) }
        }
        return []
    }

    private static func features(_ bytes: [UInt8], _ layer: [(Int, Value)]) throws -> [MapFeature] {
        var keys: [String] = []
        var values: [String?] = []
        var features: [Range<Int>] = []
        for (field, value) in layer {
            switch (field, value) {
            case (2, .bytes(let range)): features.append(range)
            case (3, .bytes(let range)): keys.append(try text(bytes, range))
            case (4, .bytes(let range)): values.append(try tagValue(bytes, range))
            case (5, .number(let number)): guard number == extent else { throw Malformed() }
            default: break
            }
        }
        return try features.compactMap { try feature(bytes, $0, keys, values) }
    }

    private static func feature(_ bytes: [UInt8], _ range: Range<Int>, _ keys: [String], _ values: [String?]) throws -> MapFeature? {
        var id: Int64 = 0
        var kind: MapFeature.Kind?
        var tags: [String: String] = [:]
        var parts: [[GridPoint]] = []
        for (field, value) in try fields(bytes, range) {
            switch (field, value) {
            case (1, .number(let number)): id = Int64(bitPattern: number)
            case (2, .bytes(let range)):
                let pairs = try numbers(bytes, range)
                guard pairs.count.isMultiple(of: 2) else { throw Malformed() }
                for i in stride(from: 0, to: pairs.count, by: 2) {
                    guard pairs[i] < keys.count, pairs[i + 1] < values.count else { throw Malformed() }
                    tags[keys[Int(pairs[i])]] = values[Int(pairs[i + 1])]
                }
            case (3, .number(let number)): kind = MapFeature.Kind(rawValue: number)
            case (4, .bytes(let range)): parts = try geometry(numbers(bytes, range))
            default: break
            }
        }
        return kind.map { MapFeature(id: id, kind: $0, tags: tags, parts: parts) }
    }

    private static func geometry(_ commands: [UInt64]) throws -> [[GridPoint]] {
        var parts: [[GridPoint]] = []
        var x = 0
        var y = 0
        var i = 0
        while i < commands.count {
            let command = commands[i] & 7
            let count = commands[i] >> 3
            i += 1
            if command == 7 { continue }
            guard command == 1 || (command == 2 && !parts.isEmpty), count <= (commands.count - i) / 2 else { throw Malformed() }
            for _ in 0..<count {
                x += Int(signed(commands[i] & 0xFFFF_FFFF))
                y += Int(signed(commands[i + 1] & 0xFFFF_FFFF))
                i += 2
                guard abs(x) <= maxCoordinate, abs(y) <= maxCoordinate else { throw Malformed() }
                if command == 1 { parts.append([]) }
                parts[parts.count - 1].append(GridPoint(x: x, y: y))
            }
        }
        return parts
    }

    /// Whole numbers and texts as text; the layers read here hold no others that matter.
    private static func tagValue(_ bytes: [UInt8], _ range: Range<Int>) throws -> String? {
        for (field, value) in try fields(bytes, range) {
            switch (field, value) {
            case (1, .bytes(let range)): return try text(bytes, range)
            case (4, .number(let number)), (5, .number(let number)): return String(Int64(bitPattern: number))
            case (6, .number(let number)): return String(signed(number))
            default: break
            }
        }
        return nil
    }

    private static func signed(_ number: UInt64) -> Int64 {
        Int64(bitPattern: number >> 1) ^ -Int64(bitPattern: number & 1)
    }

    private static func text(_ bytes: [UInt8], _ range: Range<Int>) throws -> String {
        guard let text = String(bytes: bytes[range], encoding: .utf8) else { throw Malformed() }
        return text
    }

    // MARK: Protocol buffers

    private enum Value {
        case number(UInt64)
        case bytes(Range<Int>)
        case other
    }

    private static func fields(_ bytes: [UInt8], _ range: Range<Int>) throws -> [(Int, Value)] {
        var fields: [(Int, Value)] = []
        var i = range.lowerBound
        while i < range.upperBound {
            let key = try varint(bytes, &i, range.upperBound)
            var length = 0
            switch key & 7 {
            case 0:
                fields.append((Int(truncatingIfNeeded: key >> 3), .number(try varint(bytes, &i, range.upperBound))))
                continue
            case 1: length = 8
            case 5: length = 4
            case 2: length = Int(clamping: try varint(bytes, &i, range.upperBound))
            default: throw Malformed()
            }
            guard length <= range.upperBound - i else { throw Malformed() }
            fields.append((Int(truncatingIfNeeded: key >> 3), key & 7 == 2 ? .bytes(i..<i + length) : .other))
            i += length
        }
        return fields
    }

    private static func numbers(_ bytes: [UInt8], _ range: Range<Int>) throws -> [UInt64] {
        var numbers: [UInt64] = []
        var i = range.lowerBound
        while i < range.upperBound { numbers.append(try varint(bytes, &i, range.upperBound)) }
        return numbers
    }

    private static func varint(_ bytes: [UInt8], _ i: inout Int, _ end: Int) throws -> UInt64 {
        var number: UInt64 = 0
        var shift: UInt64 = 0
        while i < end, shift < 64 {
            let byte = bytes[i]
            i += 1
            number |= UInt64(byte & 0x7F) << shift
            if byte < 0x80 { return number }
            shift += 7
        }
        throw Malformed()
    }
}
