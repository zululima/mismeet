package app.mismeet.protocol

import kotlin.math.cos
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class PlaceNameTest {
    // University of Helsinki's Kumpula campus, 85 m from the west edge of the square 11/1166/592.
    private val campus = LatLon(60.2045, 24.9625)
    private val metresPerLon = cos(Math.toRadians(campus.latitude)) * 111_320.0

    private fun place(id: Long, place: String, name: String, x: Double, y: Double) =
        Place(id, place, name, LatLon(campus.latitude + y / 110_574.0, campus.longitude + x / metresPerLon))

    @Test
    fun cellsReachFiveKilometresWithTheirSquares() {
        assertEquals(listOf(MapSquare(11, 1165, 592), MapSquare(11, 1166, 592)), PlaceNames.cells(campus))
        assertEquals(listOf(MapSquare(11, 1177, 459), MapSquare(11, 1177, 460)), PlaceNames.cells(LatLon(69.9, 27.0)))
        assertEquals(listOf(MapSquare(11, 1884, 1228)), PlaceNames.cells(LatLon(-33.87, 151.21)))
    }

    @Test
    fun aCellIsLoadedAsItsFourSquares() {
        assertEquals(
            listOf(MapSquare(12, 2332, 1184), MapSquare(12, 2333, 1184), MapSquare(12, 2332, 1185), MapSquare(12, 2333, 1185)),
            PlaceNames.squares(MapSquare(11, 1166, 592)),
        )
    }

    @Test
    fun parseKeepsNamedPlaces() {
        val place = PlaceNames.parse(TestSquare.data, MapSquare(12, 2331, 1184)).single()
        assertEquals(421L, place.id)
        assertEquals("suburb", place.place)
        assertEquals("Käpylä", place.name)
        assertEquals(60.2179907, place.point.latitude, 1e-6)
        assertEquals(24.8950195, place.point.longitude, 1e-6)
    }

    @Test
    fun namesTheDistrictRatherThanTheCity() {
        val places = listOf(
            place(1, "city", "Helsinki", 300.0, 0.0),
            place(2, "suburb", "Kumpula", 0.0, 800.0),
            place(3, "neighbourhood", "Kumpulan kampus", 0.0, 90.0),
        )
        assertEquals("Kumpula", PlaceNames.name(campus, places))
    }

    @Test
    fun townAndVillageCountAsDistricts() {
        assertEquals("Near", PlaceNames.name(campus, listOf(place(1, "suburb", "Far", 2_000.0, 0.0), place(2, "town", "Near", 0.0, -1_500.0))))
        assertEquals("Kylä", PlaceNames.name(campus, listOf(place(1, "village", "Kylä", 4_900.0, 0.0), place(2, "city", "Kaupunki", 100.0, 0.0))))
    }

    @Test
    fun fallsBackToTheCityAndThenToNothing() {
        assertEquals("Helsinki", PlaceNames.name(campus, listOf(place(1, "suburb", "Far", 5_100.0, 0.0), place(2, "city", "Helsinki", 0.0, 3_000.0))))
        assertNull(PlaceNames.name(campus, listOf(place(1, "suburb", "Far", 5_100.0, 0.0), place(2, "city", "Helsinki", 0.0, -5_100.0))))
        assertNull(PlaceNames.name(campus, emptyList()))
    }

    @Test
    fun tieGoesToTheLowerId() {
        assertEquals("West", PlaceNames.name(campus, listOf(place(7, "suburb", "East", 1_000.0, 0.0), place(5, "suburb", "West", -1_000.0, 0.0))))
    }

    @Test
    fun kumpulaCampusFromOpenStreetMap() {
        val places = listOf(
            Place(1, "suburb", "Kumpula", LatLon(60.2093602, 24.9646243)),
            Place(2, "suburb", "Toukola", LatLon(60.2084442, 24.9721468)),
            Place(3, "suburb", "Hermanni", LatLon(60.1967824, 24.9672281)),
            Place(4, "suburb", "Vallila", LatLon(60.1944516, 24.9564189)),
            Place(5, "city", "Helsinki", LatLon(60.1674, 24.9426)),
        )
        assertEquals("Kumpula", PlaceNames.name(campus, places))
    }
}
