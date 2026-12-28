package app.mismeet.android.location

import android.content.Context
import android.util.Log
import app.mismeet.protocol.MapSquare
import app.mismeet.protocol.ProtocolConstants
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Squares of OpenFreeMap for the roads and names of spec sections 8.6 and 8.7, cached in the cache directory. */
class MapSquares(private val context: Context) {
    private class Address(val template: String, val readAt: Long)

    private val directory = File(context.cacheDir, "squares")

    @Volatile
    private var address: Address? = null

    /** The square as [parse] reads it, null when it can be neither loaded nor read. */
    suspend fun <T : Any> load(square: MapSquare, nowSeconds: Long, parse: (ByteArray, MapSquare) -> T): T? = withContext(Dispatchers.IO) {
        val file = File(directory, "${square.zoom}_${square.x}_${square.y}.pbf")
        val cached = file.takeIf { it.exists() && nowSeconds - it.lastModified() / 1000 < ProtocolConstants.MAP_SQUARE_CACHE_SECONDS }
        cached?.let { runCatching { parse(it.readBytes(), square) }.getOrNull() }
            ?: fetch(square, nowSeconds)?.let { data ->
                runCatching { parse(data, square) }.getOrNull()?.also {
                    // Answers of the Overpass API, which versions up to build 20 asked.
                    listOf("roads", "places").forEach { File(context.cacheDir, it).deleteRecursively() }
                    directory.mkdirs()
                    file.writeBytes(data)
                }
            }
    }

    private fun fetch(square: MapSquare, nowSeconds: Long): ByteArray? {
        val current = address?.takeIf { nowSeconds - it.readAt < ProtocolConstants.MAP_ADDRESS_SECONDS }
            ?: get(ProtocolConstants.MAP_ADDRESS_DOCUMENT, "the map address")
                ?.let { MapSquare.template(it.decodeToString()) }
                ?.let { Address(it, nowSeconds) }
                ?.also { address = it }
            ?: return null
        return get(square.address(current.template), "square ${square.zoom}_${square.x}_${square.y}") ?: null.also { address = null }
    }

    /** The body of [url], null unless it answers 200; [what] names it in debug logs. */
    private fun get(url: String, what: String): ByteArray? = runCatching {
        val connection = URL(url).openConnection() as HttpURLConnection
        try {
            connection.connectTimeout = 10_000
            connection.readTimeout = 30_000
            connection.setRequestProperty("User-Agent", "${context.packageName} (https://github.com/zululima/mismeet)")
            if (connection.responseCode == 200) {
                connection.inputStream.use { it.readBytes() }
            } else {
                // The square says roughly where a contact is, so it stays at debug level.
                Log.d("Mismeet", "OpenFreeMap answered ${connection.responseCode} for $what")
                null
            }
        } finally {
            connection.disconnect()
        }
    }.onFailure { Log.d("Mismeet", "OpenFreeMap failed for $what: $it") }.getOrNull()
}
