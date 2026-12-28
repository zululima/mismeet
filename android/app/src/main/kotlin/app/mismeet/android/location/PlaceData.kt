package app.mismeet.android.location

import app.mismeet.protocol.LatLon
import app.mismeet.protocol.MapSquare
import app.mismeet.protocol.Place
import app.mismeet.protocol.PlaceNames
import app.mismeet.protocol.ProtocolConstants
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/** Place cells for the names of spec section 8.7, from OpenFreeMap. */
class PlaceData(private val squares: MapSquares) {
    private val cells = mutableMapOf<MapSquare, List<Place>>()
    private val failedAt = mutableMapOf<MapSquare, Long>()
    private val lock = Mutex()

    suspend fun name(point: LatLon, nowSeconds: Long): String? = lock.withLock {
        val places = PlaceNames.cells(point).flatMap { load(it, nowSeconds) ?: return@withLock null }
        PlaceNames.name(point, places)
    }

    private suspend fun load(cell: MapSquare, nowSeconds: Long): List<Place>? {
        cells[cell]?.let { return it }
        if (failedAt[cell]?.let { nowSeconds - it < ProtocolConstants.RATE_LIMIT_BACKOFF_SECONDS } == true) return null
        val places = PlaceNames.squares(cell).flatMap { square ->
            squares.load(square, nowSeconds, PlaceNames::parse) ?: return null.also { failedAt[cell] = nowSeconds }
        }
        cells[cell] = places
        return places
    }
}
