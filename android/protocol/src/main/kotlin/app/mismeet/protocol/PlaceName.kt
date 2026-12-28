package app.mismeet.protocol

import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max

data class Place(val id: Long, val place: String, val name: String, val point: LatLon)

object PlaceNames {
    const val METRES_PER_LAT = 110_574.0

    fun metresPerLon(latitude: Double) = cos(Math.toRadians(latitude)) * 111_320.0

    /** The cells a name needs, whose squares hold the places up to one square beyond their edges. */
    fun cells(point: LatLon): List<MapSquare> {
        val square = cos(Math.toRadians(point.latitude)) * 40_075_016.686 / (1 shl ProtocolConstants.PLACE_SQUARE_ZOOM)
        val reach = max(ProtocolConstants.PLACE_NAME_METRES - square, 0.0)
        val dLat = reach / METRES_PER_LAT
        val dLon = reach / metresPerLon(point.latitude)
        val zoom = ProtocolConstants.PLACE_CELL_ZOOM
        val northWest = MapSquare.of(LatLon(point.latitude + dLat, point.longitude - dLon), zoom)
        val southEast = MapSquare.of(LatLon(point.latitude - dLat, point.longitude + dLon), zoom)
        return (northWest.y..southEast.y).flatMap { y -> (northWest.x..southEast.x).map { x -> MapSquare(zoom, x, y) } }
    }

    /** The four squares a place cell is loaded as. */
    fun squares(cell: MapSquare): List<MapSquare> =
        listOf(0 to 0, 1 to 0, 0 to 1, 1 to 1).map { (x, y) -> MapSquare(cell.zoom + 1, cell.x * 2 + x, cell.y * 2 + y) }

    fun parse(data: ByteArray, square: MapSquare): List<Place> =
        VectorTile.features(data, "place").filter { it.kind == MapFeature.Kind.POINT }.mapNotNull { feature ->
            val place = feature.tags["class"] ?: return@mapNotNull null
            val name = feature.tags["name"] ?: return@mapNotNull null
            val point = feature.parts.firstOrNull()?.firstOrNull() ?: return@mapNotNull null
            Place(feature.id, place, name, square.latLon(point))
        }

    /** The name of a position from the places of the cells around it, null when none is near. */
    fun name(point: LatLon, places: List<Place>): String? {
        val metresPerLon = metresPerLon(point.latitude)
        fun nearest(kinds: Set<String>): Place? = places.filter { it.place in kinds }
            .map { it to hypot((it.point.longitude - point.longitude) * metresPerLon, (it.point.latitude - point.latitude) * METRES_PER_LAT) }
            .filter { it.second <= ProtocolConstants.PLACE_NAME_METRES }
            .minWithOrNull(compareBy<Pair<Place, Double>> { it.second }.thenBy { it.first.id })?.first
        return (nearest(setOf("suburb", "town", "village")) ?: nearest(setOf("city")))?.name
    }
}
