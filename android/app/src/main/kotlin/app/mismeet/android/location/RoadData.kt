package app.mismeet.android.location

import app.mismeet.protocol.EstimateResult
import app.mismeet.protocol.LatLon
import app.mismeet.protocol.LocationPayload
import app.mismeet.protocol.MapSquare
import app.mismeet.protocol.ProtocolConstants
import app.mismeet.protocol.RoadEstimator
import app.mismeet.protocol.RoadNetwork
import app.mismeet.protocol.RoadSquare
import app.mismeet.protocol.RoadWay
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/** Road cells for the estimates of spec section 8.6, from OpenFreeMap. */
class RoadData(private val squares: MapSquares) {
    private val cells = LinkedHashMap<MapSquare, List<RoadWay>>()
    private val failedAt = mutableMapOf<MapSquare, Long>()
    private var network = RoadNetwork(emptyList())
    private val lock = Mutex()

    suspend fun estimate(payload: LocationPayload, nowSeconds: Long): EstimateResult.Estimate? = lock.withLock { estimateLocked(payload, nowSeconds) }

    private suspend fun estimateLocked(payload: LocationPayload, nowSeconds: Long): EstimateResult.Estimate? {
        val fix = LatLon(payload.latitude, payload.longitude)
        val skipped = mutableSetOf<MapSquare>()
        var loads = 0
        while (true) {
            val unavailable = skipped + failedAt.filterValues { nowSeconds - it < ProtocolConstants.RATE_LIMIT_BACKOFF_SECONDS }.keys
            when (val result = RoadEstimator.estimate(fix, payload.speed, payload.course, nowSeconds - payload.fixTime, network, cells.keys, unavailable)) {
                is EstimateResult.Estimate -> return result
                EstimateResult.None -> return null
                is EstimateResult.NeedsCell ->
                    if (loads < ProtocolConstants.ROAD_CELLS_PER_ESTIMATE && load(result.cell, nowSeconds)) loads++ else skipped += result.cell
            }
        }
    }

    private suspend fun load(cell: MapSquare, nowSeconds: Long): Boolean {
        val ways = squares.load(cell, nowSeconds, RoadSquare::parse)
        if (ways == null) {
            failedAt[cell] = nowSeconds
            return false
        }
        cells[cell] = ways
        while (cells.size > MAX_CELLS_IN_MEMORY) cells.remove(cells.keys.first())
        network = withContext(Dispatchers.Default) { RoadNetwork(cells.values.flatten()) }
        return true
    }

    private companion object {
        const val MAX_CELLS_IN_MEMORY = 48
    }
}
