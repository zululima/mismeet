import Foundation

/// Road cells for the estimates of spec section 8.6, from OpenFreeMap.
actor RoadData {
    private static let maxCellsInMemory = 48
    private var cells: [MapSquare: [RoadWay]] = [:]
    private var order: [MapSquare] = []
    private var failedAt: [MapSquare: Date] = [:]
    private var network = RoadNetwork([])

    func estimate(_ payload: LocationPayload, now: Date) async -> (mode: TravelMode, path: [LatLon], point: LatLon)? {
        let fix = LatLon(latitude: payload.latitude, longitude: payload.longitude)
        let age = Int64(now.timeIntervalSince1970) - Int64(payload.fixTime)
        var skipped = Set<MapSquare>()
        var loads = 0
        while true {
            let backedOff = failedAt.filter { now.timeIntervalSince($0.value) < ProtocolConstants.rateLimitBackoffSeconds }.keys
            let result = RoadEstimator.estimate(fix: fix, speed: payload.speed, heading: payload.course, ageSeconds: age,
                                                network: network, loaded: Set(cells.keys), unavailable: skipped.union(backedOff))
            switch result {
            case .estimate(let mode, let path, let point):
                return (mode, path, point)
            case .none:
                return nil
            case .needsCell(let cell):
                if loads < ProtocolConstants.roadCellsPerEstimate, await load(cell, now: now) {
                    loads += 1
                } else {
                    skipped.insert(cell)
                }
            }
        }
    }

    private func load(_ cell: MapSquare, now: Date) async -> Bool {
        guard let ways = await MapSquares.shared.load(cell, now: now, parse: RoadSquare.parse) else {
            failedAt[cell] = now
            return false
        }
        cells[cell] = ways
        order.removeAll { $0 == cell }
        order.append(cell)
        while order.count > Self.maxCellsInMemory {
            cells[order.removeFirst()] = nil
        }
        network = RoadNetwork(cells.values.flatMap { $0 })
        return true
    }
}
