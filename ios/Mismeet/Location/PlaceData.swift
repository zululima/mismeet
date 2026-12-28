import Foundation

/// Place cells for the names of spec section 8.7, from OpenFreeMap.
actor PlaceData {
    private var cells: [MapSquare: [Place]] = [:]
    private var failedAt: [MapSquare: Date] = [:]

    func name(at point: LatLon, now: Date) async -> String? {
        var places: [Place] = []
        for cell in PlaceNames.cells(around: point) {
            guard let loaded = await load(cell, now: now) else { return nil }
            places += loaded
        }
        return PlaceNames.name(at: point, places: places)
    }

    private func load(_ cell: MapSquare, now: Date) async -> [Place]? {
        if let places = cells[cell] { return places }
        if let failed = failedAt[cell], now.timeIntervalSince(failed) < ProtocolConstants.rateLimitBackoffSeconds { return nil }
        var places: [Place] = []
        for square in PlaceNames.squares(of: cell) {
            guard let loaded = await MapSquares.shared.load(square, now: now, parse: PlaceNames.parse) else {
                // A lookup cancelled because the contacts changed is no failure of OpenFreeMap.
                if !Task.isCancelled { failedAt[cell] = now }
                return nil
            }
            places += loaded
        }
        cells[cell] = places
        return places
    }
}
