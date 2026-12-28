package app.mismeet.protocol

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.asinh
import kotlin.math.atan
import kotlin.math.roundToLong
import kotlin.math.sinh
import kotlin.math.tan
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/** A point of the Web Mercator grid of spec section 8.6, 4096 points to a square's side. */
data class GridPoint(val x: Int, val y: Int) {
    fun latLon(zoom: Int): LatLon {
        val n = width(zoom)
        return LatLon(Math.toDegrees(atan(sinh(PI * (1 - 2 * y / n)))), x / n * 360 - 180)
    }

    companion object {
        const val SQUARE_SIDE = 4096
        private const val MAX_LATITUDE = 85.0511

        fun of(point: LatLon, zoom: Int): GridPoint {
            val n = width(zoom)
            val latitude = Math.toRadians(point.latitude.coerceIn(-MAX_LATITUDE, MAX_LATITUDE))
            return GridPoint(held((point.longitude + 180) / 360 * n, n), held((1 - asinh(tan(latitude)) / PI) / 2 * n, n))
        }

        private fun width(zoom: Int): Double = (1L shl zoom) * SQUARE_SIDE.toDouble()

        private fun held(value: Double, n: Double): Int = value.roundToLong().coerceIn(0, n.toLong() - 1).toInt()
    }
}

/** A vector map square of OpenFreeMap. */
data class MapSquare(val zoom: Int, val x: Int, val y: Int) {
    fun latLon(point: GridPoint): LatLon = GridPoint(x * GridPoint.SQUARE_SIDE + point.x, y * GridPoint.SQUARE_SIDE + point.y).latLon(zoom)

    /** The address of the square from the template of the TileJSON document, spec section 8.6. */
    fun address(template: String): String = template.replace("{z}", "$zoom").replace("{x}", "$x").replace("{y}", "$y")

    companion object {
        fun of(point: LatLon, zoom: Int): MapSquare {
            val grid = GridPoint.of(point, zoom)
            return MapSquare(zoom, grid.x / GridPoint.SQUARE_SIDE, grid.y / GridPoint.SQUARE_SIDE)
        }

        /** The squares of zoom 14 a grid point of that zoom lies in, more than one when it is on an edge. */
        fun roadCells(point: GridPoint): List<MapSquare> {
            fun indices(value: Int): IntRange {
                val index = value / GridPoint.SQUARE_SIDE
                return if (value % GridPoint.SQUARE_SIDE == 0) index - 1..index else index..index
            }
            return indices(point.y).flatMap { y -> indices(point.x).map { x -> MapSquare(ProtocolConstants.ROAD_CELL_ZOOM, x, y) } }
        }

        fun template(document: String): String? =
            runCatching { Json.parseToJsonElement(document).jsonObject["tiles"]?.jsonArray?.firstOrNull()?.jsonPrimitive?.content }.getOrNull()
    }
}

/** A feature of a vector map square, its points relative to the square's north-west corner. */
data class MapFeature(val id: Long, val kind: Kind, val tags: Map<String, String>, val parts: List<List<GridPoint>>) {
    enum class Kind(internal val number: Long) { POINT(1), LINE(2) }
}

/** Reads one layer of a Mapbox Vector Tile. Anything unreadable throws, since it comes off the network. */
object VectorTile {
    class Malformed : Exception("unreadable map square")

    private const val MAX_COORDINATE = 1 shl 20

    fun features(data: ByteArray, layer: String): List<MapFeature> {
        for (field in Message(data, 0, data.size).fields()) {
            val fields = (if (field.number == 3) field.message else null)?.fields() ?: continue
            if (fields.any { it.number == 1 && it.message?.text() == layer }) return features(fields)
        }
        return emptyList()
    }

    private fun features(layer: List<Field>): List<MapFeature> {
        val keys = mutableListOf<String>()
        val values = mutableListOf<String?>()
        val features = mutableListOf<Message>()
        for (field in layer) {
            when (field.number) {
                2 -> field.message?.let { features += it }
                3 -> field.message?.let { keys += it.text() }
                4 -> field.message?.let { values += tagValue(it) }
                5 -> if (field.value != GridPoint.SQUARE_SIDE.toLong()) throw Malformed()
            }
        }
        return features.mapNotNull { feature(it, keys, values) }
    }

    private fun feature(message: Message, keys: List<String>, values: List<String?>): MapFeature? {
        var id = 0L
        var kind: MapFeature.Kind? = null
        val tags = mutableMapOf<String, String>()
        var parts = emptyList<List<GridPoint>>()
        for (field in message.fields()) {
            when (field.number) {
                1 -> id = field.value ?: id
                2 -> {
                    val pairs = field.message?.numbers().orEmpty()
                    if (pairs.size % 2 != 0) throw Malformed()
                    for (i in pairs.indices step 2) {
                        if (pairs[i] !in keys.indices || pairs[i + 1] !in values.indices) throw Malformed()
                        values[pairs[i + 1].toInt()]?.let { tags[keys[pairs[i].toInt()]] = it }
                    }
                }
                3 -> kind = MapFeature.Kind.entries.firstOrNull { it.number == field.value }
                4 -> parts = geometry(field.message?.numbers().orEmpty())
            }
        }
        return kind?.let { MapFeature(id, it, tags, parts) }
    }

    private fun geometry(commands: List<Long>): List<List<GridPoint>> {
        val parts = mutableListOf<MutableList<GridPoint>>()
        var x = 0L
        var y = 0L
        var i = 0
        while (i < commands.size) {
            val command = commands[i] and 7
            val count = commands[i] ushr 3
            i++
            if (command == 7L) continue
            if (command != 1L && (command != 2L || parts.isEmpty()) || count > (commands.size - i) / 2) throw Malformed()
            repeat(count.toInt()) {
                x += signed(commands[i] and 0xFFFFFFFFL)
                y += signed(commands[i + 1] and 0xFFFFFFFFL)
                i += 2
                if (abs(x) > MAX_COORDINATE || abs(y) > MAX_COORDINATE) throw Malformed()
                if (command == 1L) parts += mutableListOf<GridPoint>()
                parts.last() += GridPoint(x.toInt(), y.toInt())
            }
        }
        return parts
    }

    /** Whole numbers and texts as text; the layers read here hold no others that matter. */
    private fun tagValue(message: Message): String? {
        for (field in message.fields()) {
            when (field.number) {
                1 -> return field.message?.text()
                4, 5 -> return field.value?.toString()
                6 -> return field.value?.let { signed(it).toString() }
            }
        }
        return null
    }

    private fun signed(number: Long): Long = (number ushr 1) xor -(number and 1)

    private operator fun IntRange.contains(value: Long): Boolean = value in first.toLong()..last.toLong()

    /** A field of a protocol buffer: a number, a stretch of bytes, or neither for the kinds not read here. */
    private class Field(val number: Int, val value: Long?, val message: Message?)

    private class Message(private val data: ByteArray, private var at: Int, private val end: Int) {
        fun fields(): List<Field> {
            val fields = mutableListOf<Field>()
            while (at < end) {
                val key = varint()
                val number = (key ushr 3).toInt()
                when ((key and 7).toInt()) {
                    0 -> fields += Field(number, varint(), null)
                    1 -> skip(8)
                    2 -> {
                        val length = varint()
                        val start = at
                        skip(length)
                        fields += Field(number, null, Message(data, start, at))
                    }
                    5 -> skip(4)
                    else -> throw Malformed()
                }
            }
            return fields
        }

        fun numbers(): List<Long> {
            val numbers = mutableListOf<Long>()
            while (at < end) numbers += varint()
            return numbers
        }

        fun text(): String = String(data, at, end - at, Charsets.UTF_8)

        private fun skip(length: Long) {
            if (length < 0 || length > end - at) throw Malformed()
            at += length.toInt()
        }

        private fun varint(): Long {
            var number = 0L
            var shift = 0
            while (at < end && shift < 64) {
                val byte = data[at++].toLong()
                number = number or ((byte and 0x7F) shl shift)
                if (byte >= 0) return number
                shift += 7
            }
            throw Malformed()
        }
    }
}
