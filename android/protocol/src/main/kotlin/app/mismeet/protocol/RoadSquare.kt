package app.mismeet.protocol

import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/** The ways of a road cell, cut to its square and joined inside it, spec section 8.6. */
object RoadSquare {
    private val KEPT_TAGS = setOf("class", "subclass", "oneway", "bicycle", "foot")

    fun parse(data: ByteArray, square: MapSquare): List<RoadWay> {
        val pieces = VectorTile.features(data, "transportation").filter { it.kind == MapFeature.Kind.LINE }
            .map { RoadWay(it.id, it.tags.filterKeys(KEPT_TAGS::contains), emptyList()) to it.parts }
            .filter { (way, _) -> way.isUsable }
            .flatMap { (way, parts) -> parts.flatMap(::cut).map { way to it } }
        return join(pieces.map { it.second }).mapIndexed { i, line -> pieces[i].first.copy(points = line.map(square::latLon)) }
    }

    /** The pieces of a line that lie in the square, ending where it crosses an edge. */
    fun cut(line: List<GridPoint>): List<List<GridPoint>> {
        val pieces = mutableListOf<List<GridPoint>>()
        var piece = mutableListOf<GridPoint>()
        fun finish() {
            if (piece.size > 1) pieces += piece
            piece = mutableListOf()
        }
        for ((p, q) in line.zipWithNext()) {
            val (a, b) = clip(p, q) ?: continue
            if (a == b) continue
            if (piece.lastOrNull() != a) {
                finish()
                piece += a
            }
            piece += b
            if (b != q) finish()
        }
        finish()
        return pieces
    }

    /** The part of a segment inside the square, by the Liang-Barsky algorithm. */
    private fun clip(p: GridPoint, q: GridPoint): Pair<GridPoint, GridPoint>? {
        val side = GridPoint.SQUARE_SIDE
        val dx = q.x - p.x
        val dy = q.y - p.y
        var start = 0.0
        var end = 1.0
        for ((direction, room) in listOf(-dx to p.x, dx to side - p.x, -dy to p.y, dy to side - p.y)) {
            if (direction == 0) {
                if (room < 0) return null
            } else {
                val t = room.toDouble() / direction
                if (direction < 0) start = max(start, t) else end = min(end, t)
            }
        }
        if (start > end) return null
        fun point(t: Double) = GridPoint(floor(p.x + dx * t + 0.5).toInt(), floor(p.y + dy * t + 0.5).toInt())
        return (if (start == 0.0) p else point(start)) to (if (end == 1.0) q else point(end))
    }

    private class Spot(val segment: Int, val along: Double, val distance: Double)

    /** Makes each line's end that lies on another line a point of that line, so that the two meet there. */
    fun join(lines: List<List<GridPoint>>): List<List<GridPoint>> {
        val side = GridPoint.SQUARE_SIDE
        val reach = ProtocolConstants.ROAD_JOIN_DISTANCE
        val margin = ceil(reach).toInt()
        fun bucket(value: Int) = value shr 6
        val buckets = lines.flatMap { listOf(it.first(), it.last()) }.distinct()
            .filter { it.x % side != 0 && it.y % side != 0 }
            .groupBy { GridPoint(bucket(it.x), bucket(it.y)) }

        return lines.map { line ->
            val own = line.toSet()
            val nearest = mutableMapOf<GridPoint, Spot>()
            line.zipWithNext().forEachIndexed { i, (p, q) ->
                val dx = (q.x - p.x).toDouble()
                val dy = (q.y - p.y).toDouble()
                for (x in bucket(min(p.x, q.x) - margin)..bucket(max(p.x, q.x) + margin)) {
                    for (y in bucket(min(p.y, q.y) - margin)..bucket(max(p.y, q.y) + margin)) {
                        for (end in buckets[GridPoint(x, y)].orEmpty()) {
                            if (end in own) continue
                            val along = ((end.x - p.x) * dx + (end.y - p.y) * dy) / (dx * dx + dy * dy)
                            if (along <= 0 || along >= 1) continue
                            val distance = hypot(p.x - end.x + dx * along, p.y - end.y + dy * along)
                            if (distance <= reach && distance < (nearest[end]?.distance ?: Double.POSITIVE_INFINITY)) {
                                nearest[end] = Spot(i, along, distance)
                            }
                        }
                    }
                }
            }
            if (nearest.isEmpty()) return@map line
            val added = nearest.entries.groupBy { it.value.segment }
            line.indices.flatMap { i ->
                listOf(line[i]) + added[i].orEmpty()
                    .sortedWith(compareBy({ it.value.along }, { it.key.x }, { it.key.y }))
                    .map { it.key }
            }
        }
    }
}
