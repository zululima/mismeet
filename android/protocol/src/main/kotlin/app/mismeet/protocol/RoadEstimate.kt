package app.mismeet.protocol

import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.min

data class LatLon(val latitude: Double, val longitude: Double)

enum class TravelMode {
    FOOT, BIKE, CAR;

    companion object {
        fun of(speed: Double): TravelMode = when {
            speed >= ProtocolConstants.CAR_SPEED_FROM -> CAR
            speed >= ProtocolConstants.BIKE_SPEED_FROM -> BIKE
            else -> FOOT
        }
    }
}

data class RoadWay(val id: Long, val tags: Map<String, String>, val points: List<LatLon>) {
    private val kind: String? get() = if (tags["class"] == "path") tags["subclass"] else tags["class"]

    val isUsable: Boolean get() = kind in CAR_WAYS || kind in FOOT_WAYS

    fun allows(mode: TravelMode, forward: Boolean): Boolean {
        val kind = kind ?: return false
        return when (mode) {
            TravelMode.CAR -> kind in CAR_WAYS && when (tags["oneway"]) {
                "1" -> forward
                "-1" -> !forward
                else -> true
            }
            TravelMode.BIKE -> tags["bicycle"] != "no" &&
                (kind in BIKE_WAYS || kind in setOf("footway", "pedestrian") && tags["bicycle"] in setOf("yes", "designated"))
            TravelMode.FOOT -> tags["foot"] != "no" && kind in FOOT_WAYS
        }
    }

    private companion object {
        val CAR_WAYS = setOf("motorway", "trunk", "primary", "secondary", "tertiary", "minor")
        val BIKE_WAYS = setOf("cycleway", "path", "track", "minor", "tertiary", "secondary", "primary")
        val FOOT_WAYS = BIKE_WAYS + setOf("footway", "pedestrian")
    }
}

/** The ways of the loaded cells, joined where they share a grid point and across the cells' edges. */
class RoadNetwork(ways: Collection<RoadWay>) {
    internal class Segment(
        val way: RoadWay,
        val from: LatLon,
        val to: LatLon,
        val forward: Boolean,
        val fromNode: GridPoint,
        val toNode: GridPoint,
    )

    internal val segments: List<Segment>
    internal val leaving: Map<GridPoint, List<Segment>>

    init {
        val lines = ways.map { way -> way.points.map { GridPoint.of(it, ProtocolConstants.ROAD_CELL_ZOOM) } }
        val joined = joinedEnds(lines)
        segments = ways.zip(lines).flatMap { (way, line) ->
            val nodes = line.map { joined[it] ?: it }
            (1 until nodes.size).filter { nodes[it - 1] != nodes[it] }.flatMap { i ->
                val a = way.points[i - 1]
                val b = way.points[i]
                listOf(Segment(way, a, b, true, nodes[i - 1], nodes[i]), Segment(way, b, a, false, nodes[i], nodes[i - 1]))
            }
        }
        leaving = segments.groupBy { it.fromNode }
    }

    private companion object {
        /** The line ends that lie close together on one edge of the cells, each with the node it joins. */
        fun joinedEnds(lines: List<List<GridPoint>>): Map<GridPoint, GridPoint> {
            val side = GridPoint.SQUARE_SIDE
            val reach = ProtocolConstants.ROAD_EDGE_JOIN_DISTANCE
            val ends = lines.filter { it.isNotEmpty() }.flatMap { listOf(it.first(), it.last()) }.distinct()
            val joined = mutableMapOf<GridPoint, GridPoint>()
            ends.filter { it.x % side == 0 }.sortedWith(compareBy({ it.x }, { it.y })).zipWithNext { a, b ->
                if (a.x == b.x && b.y - a.y <= reach) joined[b] = joined[a] ?: a
            }
            ends.filter { it.y % side == 0 && it.x % side != 0 }.sortedWith(compareBy({ it.y }, { it.x })).zipWithNext { a, b ->
                if (a.y == b.y && b.x - a.x <= reach) joined[b] = joined[a] ?: a
            }
            return joined
        }
    }
}

sealed interface EstimateResult {
    data class Estimate(val mode: TravelMode, val path: List<LatLon>, val point: LatLon) : EstimateResult
    data class NeedsCell(val cell: MapSquare) : EstimateResult
    data object None : EstimateResult
}

/**
 * Spec section 8.6. A cell that is neither loaded nor unavailable comes back as [EstimateResult.NeedsCell];
 * the caller loads it and asks again, and counts the loads against the limit per estimate.
 */
object RoadEstimator {
    fun estimate(
        fix: LatLon,
        speed: Double?,
        heading: Int?,
        ageSeconds: Long,
        network: RoadNetwork,
        loaded: Set<MapSquare>,
        unavailable: Set<MapSquare> = emptySet(),
    ): EstimateResult {
        if (speed == null || heading == null || speed < ProtocolConstants.ESTIMATE_MIN_SPEED) return EstimateResult.None
        if (ageSeconds > ProtocolConstants.ESTIMATE_MAX_FIX_AGE_SECONDS) return EstimateResult.None
        val length = speed * min(ageSeconds.coerceAtLeast(0), ProtocolConstants.ESTIMATE_SPAN_SECONDS)
        if (length <= 0) return EstimateResult.None
        val mode = TravelMode.of(speed)
        val plane = Plane(fix)
        startCells(plane).firstOrNull { it !in loaded && it !in unavailable }?.let { return EstimateResult.NeedsCell(it) }

        val start = network.segments
            .filter { it.way.allows(mode, it.forward) && angle(plane.bearing(it.from, it.to), heading.toDouble()) <= ProtocolConstants.ROAD_SNAP_BEARING_DEGREES }
            .map { it to plane.closest(it.from, it.to) }
            .filter { (_, snap) -> hypot(snap.first, snap.second) <= ProtocolConstants.ROAD_SNAP_METRES }
            .minWithOrNull(
                compareBy<Pair<RoadNetwork.Segment, Pair<Double, Double>>> { (_, snap) -> hypot(snap.first, snap.second) }
                    .thenBy { (segment, _) -> angle(plane.bearing(segment.from, segment.to), heading.toDouble()) }
                    .thenBy { (segment, _) -> segment.way.id },
            ) ?: return EstimateResult.None

        var segment = start.first
        var position = start.second
        var remaining = length
        val path = mutableListOf(plane.point(position))
        repeat(MAX_STEPS) {
            val end = plane.xy(segment.to)
            val left = hypot(end.first - position.first, end.second - position.second)
            if (remaining <= left) {
                val t = remaining / left
                val stop = plane.point(position.first + (end.first - position.first) * t, position.second + (end.second - position.second) * t)
                return EstimateResult.Estimate(mode, path + stop, stop)
            }
            remaining -= left
            position = end
            path += segment.to
            val missing = MapSquare.roadCells(GridPoint.of(segment.to, ProtocolConstants.ROAD_CELL_ZOOM)).filter { it !in loaded }
            if (missing.isNotEmpty()) {
                return if (missing.any { it in unavailable }) EstimateResult.Estimate(mode, path, segment.to) else EstimateResult.NeedsCell(missing.first())
            }
            val bearing = plane.bearing(segment.from, segment.to)
            val current = segment
            segment = network.leaving[current.toNode].orEmpty()
                .filter { it.way.allows(mode, it.forward) && it.toNode != current.fromNode }
                .minWithOrNull(
                    compareBy<RoadNetwork.Segment> { angle(plane.bearing(it.from, it.to), bearing) }
                        .thenBy { if (it.way.id == current.way.id) 0 else 1 }
                        .thenBy { it.way.id },
                ) ?: return EstimateResult.Estimate(mode, path, current.to)
        }
        return EstimateResult.Estimate(mode, path, path.last())
    }

    /** The cells of the fix and of the points one snap distance north, south, east and west of it. */
    fun startCells(fix: LatLon): List<MapSquare> = startCells(Plane(fix))

    private fun startCells(plane: Plane): List<MapSquare> {
        val d = ProtocolConstants.ROAD_SNAP_METRES
        return listOf(0.0 to 0.0, 0.0 to d, 0.0 to -d, d to 0.0, -d to 0.0)
            .map { (x, y) -> MapSquare.of(plane.point(x, y), ProtocolConstants.ROAD_CELL_ZOOM) }
            .distinct()
    }

    private fun angle(a: Double, b: Double): Double = abs((a - b + 540.0) % 360.0 - 180.0)

    private const val MAX_STEPS = 10_000

    private class Plane(private val origin: LatLon) {
        private val metresPerLon = cos(Math.toRadians(origin.latitude)) * 111_320.0

        fun xy(point: LatLon) = (point.longitude - origin.longitude) * metresPerLon to (point.latitude - origin.latitude) * METRES_PER_LAT

        fun point(x: Double, y: Double) = LatLon(origin.latitude + y / METRES_PER_LAT, origin.longitude + x / metresPerLon)

        fun point(xy: Pair<Double, Double>) = point(xy.first, xy.second)

        fun bearing(from: LatLon, to: LatLon): Double {
            val (ax, ay) = xy(from)
            val (bx, by) = xy(to)
            return (Math.toDegrees(atan2(bx - ax, by - ay)) + 360.0) % 360.0
        }

        /** The point of the segment closest to the origin, which is the fix. */
        fun closest(from: LatLon, to: LatLon): Pair<Double, Double> {
            val (ax, ay) = xy(from)
            val (bx, by) = xy(to)
            val dx = bx - ax
            val dy = by - ay
            val t = ((-ax * dx - ay * dy) / (dx * dx + dy * dy)).coerceIn(0.0, 1.0)
            return ax + dx * t to ay + dy * t
        }

        companion object {
            const val METRES_PER_LAT = 110_574.0
        }
    }
}
