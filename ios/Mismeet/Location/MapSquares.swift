import Foundation

/// Squares of OpenFreeMap for the roads and names of spec sections 8.6 and 8.7, cached in the caches directory.
actor MapSquares {
    static let shared = MapSquares()

    private let directory: URL
    private let session: URLSession
    private var address: (template: String, readAt: Date)?

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = caches.appendingPathComponent("squares", isDirectory: true)
        // Answers of the Overpass API, which versions up to 0.3.0 asked.
        for earlier in ["roads", "places"] {
            try? FileManager.default.removeItem(at: caches.appendingPathComponent(earlier, isDirectory: true))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.httpAdditionalHeaders = ["User-Agent": "app.mismeet.ios (https://github.com/zululima/mismeet)"]
        session = URLSession(configuration: configuration)
    }

    /// The square as `parse` reads it, nil when it can be neither loaded nor read.
    func load<T: Sendable>(_ square: MapSquare, now: Date, parse: @Sendable (Data, MapSquare) throws -> T) async -> T? {
        let file = directory.appendingPathComponent("\(square.zoom)_\(square.x)_\(square.y).pbf")
        if let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
           now.timeIntervalSince(modified) < ProtocolConstants.mapSquareCacheSeconds,
           let data = try? Data(contentsOf: file), let parsed = try? parse(data, square) {
            return parsed
        }
        guard let data = await fetch(square, now: now), let parsed = try? parse(data, square) else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        return parsed
    }

    private func fetch(_ square: MapSquare, now: Date) async -> Data? {
        if address.map({ now.timeIntervalSince($0.readAt) >= ProtocolConstants.mapAddressSeconds }) ?? true {
            guard let document = await get(URL(string: ProtocolConstants.mapAddressDocument)!),
                  let template = MapSquare.template(document) else { return nil }
            address = (template, now)
        }
        guard let url = address.flatMap({ square.address($0.template) }), let data = await get(url) else {
            address = nil
            return nil
        }
        return data
    }

    private func get(_ url: URL) async -> Data? {
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}
