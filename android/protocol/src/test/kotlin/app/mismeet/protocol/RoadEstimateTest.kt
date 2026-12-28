package app.mismeet.protocol

import java.util.Base64
import kotlin.math.cos
import kotlin.math.hypot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class RoadEstimateTest {
    // The middle of the square 14/9326/4742, about 600 m from each of its edges.
    private val origin = LatLon(60.16884, 24.92798)
    private val home = MapSquare(14, 9326, 4742)
    private val metresPerLon = cos(Math.toRadians(origin.latitude)) * 111_320.0

    private fun at(x: Double, y: Double) = LatLon(origin.latitude + y / 110_574.0, origin.longitude + x / metresPerLon)

    private fun way(id: Long, vararg points: Pair<Double, Double>, tags: Map<String, String> = mapOf("class" to "minor")) =
        RoadWay(id, tags, points.map { (x, y) -> at(x, y) })

    private fun estimate(
        ways: List<RoadWay>,
        speed: Double?,
        heading: Int?,
        age: Long,
        fix: LatLon = at(0.0, 5.0),
        loaded: Set<MapSquare>? = null,
        unavailable: Set<MapSquare> = emptySet(),
    ): EstimateResult {
        val cells = loaded ?: (ways.flatMap { it.points }.flatMap { MapSquare.roadCells(GridPoint.of(it, 14)) } + RoadEstimator.startCells(fix)).toSet()
        return RoadEstimator.estimate(fix, speed, heading, age, RoadNetwork(ways), cells, unavailable)
    }

    private fun assertNear(expected: LatLon, actual: LatLon) {
        val dx = (actual.longitude - expected.longitude) * metresPerLon
        val dy = (actual.latitude - expected.latitude) * 110_574.0
        assertTrue("off by ${hypot(dx, dy)} m", hypot(dx, dy) < 1.0)
    }

    private fun EstimateResult.point() = (this as EstimateResult.Estimate).point

    @Test
    fun modeFollowsSpeed() {
        assertEquals(TravelMode.FOOT, TravelMode.of(1.0))
        assertEquals(TravelMode.FOOT, TravelMode.of(2.49))
        assertEquals(TravelMode.BIKE, TravelMode.of(2.5))
        assertEquals(TravelMode.BIKE, TravelMode.of(8.49))
        assertEquals(TravelMode.CAR, TravelMode.of(8.5))
    }

    @Test
    fun noEstimateWhenSlowWithoutHeadingOrOld() {
        val road = listOf(way(1, -100.0 to 0.0, 2000.0 to 0.0))
        assertEquals(EstimateResult.None, estimate(road, 0.9, 90, 60))
        assertEquals(EstimateResult.None, estimate(road, 10.0, null, 60))
        assertEquals(EstimateResult.None, estimate(road, null, 90, 60))
        assertEquals(EstimateResult.None, estimate(road, 10.0, 90, 901))
    }

    @Test
    fun followsStraightRoad() {
        val result = estimate(listOf(way(1, -100.0 to 0.0, 2000.0 to 0.0)), 10.0, 90, 60) as EstimateResult.Estimate
        assertEquals(TravelMode.CAR, result.mode)
        assertNear(at(0.0, 0.0), result.path.first())
        assertNear(at(600.0, 0.0), result.point)
    }

    @Test
    fun spanStopsAtFiveMinutes() {
        val result = estimate(listOf(way(1, -100.0 to 0.0, 2000.0 to 0.0)), 5.0, 90, 600)
        assertNear(at(1500.0, 0.0), result.point())
    }

    @Test
    fun noEstimateWhenHeadingPointsAwayFromEveryRoad() {
        assertEquals(EstimateResult.None, estimate(listOf(way(1, -100.0 to 0.0, 2000.0 to 0.0)), 10.0, 0, 60))
    }

    @Test
    fun takesTheLeastTurnAtAJunction() {
        val ways = listOf(
            way(1, -100.0 to 0.0, 300.0 to 0.0),
            way(2, 300.0 to 0.0, 300.0 to -300.0),
            way(3, 300.0 to 0.0, 600.0 to 100.0),
        )
        val result = estimate(ways, 10.0, 90, 60)
        val along = 300.0 / hypot(300.0, 100.0)
        assertNear(at(300.0 + 300.0 * along, 100.0 * along), result.point())
    }

    @Test
    fun stopsAtADeadEnd() {
        val result = estimate(listOf(way(1, -100.0 to 0.0, 200.0 to 0.0)), 10.0, 90, 60)
        assertNear(at(200.0, 0.0), result.point())
    }

    @Test
    fun carKeepsToOneway() {
        val oneway = listOf(way(1, 500.0 to 0.0, -100.0 to 0.0, tags = mapOf("class" to "minor", "oneway" to "1")))
        assertEquals(EstimateResult.None, estimate(oneway, 10.0, 90, 60))
        assertNear(at(300.0, 0.0), estimate(oneway, 5.0, 90, 60).point())
        val against = listOf(way(1, 500.0 to 0.0, -100.0 to 0.0, tags = mapOf("class" to "minor", "oneway" to "-1")))
        assertNear(at(500.0, 0.0), estimate(against, 10.0, 90, 60).point())
        assertEquals(EstimateResult.None, estimate(against, 10.0, 270, 60))
    }

    @Test
    fun bikeUsesCycleTracksButNotMotorways() {
        val motorway = listOf(way(1, -100.0 to 0.0, 2000.0 to 0.0, tags = mapOf("class" to "motorway")))
        assertEquals(EstimateResult.None, estimate(motorway, 5.0, 90, 60))
        val footway = listOf(way(1, -100.0 to 0.0, 2000.0 to 0.0, tags = mapOf("class" to "path", "subclass" to "footway")))
        assertEquals(EstimateResult.None, estimate(footway, 5.0, 90, 60))
        val shared = listOf(way(1, -100.0 to 0.0, 2000.0 to 0.0, tags = mapOf("class" to "path", "subclass" to "footway", "bicycle" to "designated")))
        assertNear(at(300.0, 0.0), estimate(shared, 5.0, 90, 60).point())
    }

    /** A road to the east edge of the home square and one from [gap] grid points south of there onwards. */
    private fun acrossTheEdge(gap: Int): List<RoadWay> {
        val end = home.latLon(GridPoint(4096, 2048))
        val start = home.latLon(GridPoint(4096, 2048 + gap))
        return listOf(
            RoadWay(1, mapOf("class" to "minor"), listOf(at(-100.0, 0.0), end)),
            RoadWay(2, mapOf("class" to "minor"), listOf(start, at(1500.0, 0.0))),
        )
    }

    @Test
    fun asksForTheNextCellAndStopsWhenItIsUnavailable() {
        val next = MapSquare(14, 9327, 4742)
        assertEquals(EstimateResult.NeedsCell(next), estimate(acrossTheEdge(0), 20.0, 90, 60, loaded = setOf(home)))
        val stopped = estimate(acrossTheEdge(0), 20.0, 90, 60, loaded = setOf(home), unavailable = setOf(next))
        assertNear(home.latLon(GridPoint(4096, 2048)), stopped.point())
    }

    @Test
    fun joinsRoadsAcrossAnEdge() {
        assertNear(at(1200.0, 0.0), estimate(acrossTheEdge(3), 20.0, 90, 60).point())
        assertNear(home.latLon(GridPoint(4096, 2048)), estimate(acrossTheEdge(4), 20.0, 90, 60).point())
    }

    @Test
    fun squaresOfAPosition() {
        assertEquals(home, MapSquare.of(origin, 14))
        assertEquals(MapSquare(14, 15073, 9831), MapSquare.of(LatLon(-33.87, 151.21), 14))
        assertEquals(MapSquare(14, 16383, 0), MapSquare.of(LatLon(90.0, 180.0), 14))
        val point = GridPoint(38_201_721, 19_426_720)
        assertEquals(point, GridPoint.of(point.latLon(14), 14))
        assertEquals(listOf(MapSquare(14, 9326, 4742)), MapSquare.roadCells(point))
        assertEquals(
            listOf(MapSquare(14, 9326, 4741), MapSquare(14, 9327, 4741), MapSquare(14, 9326, 4742), MapSquare(14, 9327, 4742)),
            MapSquare.roadCells(GridPoint(9327 * 4096, 4742 * 4096)),
        )
    }

    @Test
    fun addressOfASquare() {
        val document = """{"tilejson":"3.0.0","tiles":["https://tiles.openfreemap.org/planet/1_pt/{z}/{x}/{y}.pbf"]}"""
        assertEquals("https://tiles.openfreemap.org/planet/1_pt/14/9326/4742.pbf", home.address(MapSquare.template(document)!!))
        assertNull(MapSquare.template("{}"))
    }

    @Test
    fun cutsALineToTheSquare() {
        val line = listOf(GridPoint(-100, 50), GridPoint(100, 150), GridPoint(100, 5000), GridPoint(300, 5000), GridPoint(300, 4000))
        assertEquals(
            listOf(
                listOf(GridPoint(0, 100), GridPoint(100, 150), GridPoint(100, 4096)),
                listOf(GridPoint(300, 4096), GridPoint(300, 4000)),
            ),
            RoadSquare.cut(line),
        )
        assertEquals(emptyList<List<GridPoint>>(), RoadSquare.cut(listOf(GridPoint(-10, 0), GridPoint(-10, 4096))))
    }

    @Test
    fun joinsAnEndToTheLineItLiesOn() {
        val road = listOf(GridPoint(0, 1000), GridPoint(2000, 1000))
        val near = listOf(GridPoint(500, 1500), GridPoint(500, 1002))
        val far = listOf(GridPoint(700, 1500), GridPoint(700, 1003))
        assertEquals(listOf(listOf(road[0], near[1], road[1]), near, far), RoadSquare.join(listOf(road, near, far)))
    }

    @Test
    fun parsesTheRoadsOfASquare() {
        fun points(vararg points: Pair<Int, Int>) = points.map { (x, y) -> home.latLon(GridPoint(x, y)) }
        assertEquals(
            listOf(
                RoadWay(
                    4212,
                    mapOf("class" to "path", "subclass" to "cycleway", "foot" to "designated"),
                    points(3000 to 2000, 3500 to 2001, 4000 to 2000, 4096 to 2048),
                ),
                RoadWay(4312, mapOf("class" to "minor", "oneway" to "-1"), points(3500 to 2500, 3500 to 2001)),
            ),
            RoadSquare.parse(TestSquare.data, home),
        )
    }

    @Test
    fun unreadableSquaresThrowOrReadWithoutHanging() {
        assertThrows(VectorTile.Malformed::class.java) { RoadSquare.parse("<html>".toByteArray(), home) }
        assertThrows(VectorTile.Malformed::class.java) { RoadSquare.parse(TestSquare.data.copyOf(TestSquare.data.size - 1), home) }
        assertEquals(emptyList<RoadWay>(), RoadSquare.parse(ByteArray(0), home))
        for (i in TestSquare.data.indices) {
            for (bit in 0 until 8) {
                val data = TestSquare.data.copyOf()
                data[i] = (data[i].toInt() xor (1 shl bit)).toByte()
                try {
                    RoadSquare.parse(data, home)
                } catch (_: VectorTile.Malformed) {
                }
            }
        }
    }
}

/**
 * A square with, in `transportation`, a cycleway across the east edge, a road that ends one grid point
 * from it, a service road and a pedestrian area, and in `place` a named suburb and a nameless village.
 */
internal object TestSquare {
    val data: ByteArray = Base64.getMimeDecoder().decode(
        """
        Gi94AgoFd2F0ZXISEggBEgIAABgDIggJAAASEgAAEhoFY2xhc3MiBgoEbGFrZSiAIBqBAngCCg50cmFuc3BvcnRhdGlvbhIoCPQgEgoAAAEBAg
        IDAwQEGAIiFQnwLqAfEtAPAIADwAEJt0KXHwpkABIWCNghEgQABQUGGAIiCQnYNognCgDlBxIRCLwiEgIABxgCIgYJAAAKFBQSFQihIxIEAAAB
        CBgDIggJAAASFAAAFBoFY2xhc3MaCHN1YmNsYXNzGgRmb290GgVsYXllchoFd2lkdGgaBm9uZXdheSIGCgRwYXRoIgoKCGN5Y2xld2F5IgwKCm
        Rlc2lnbmF0ZWQiAjACIgUVAAAgQCIHCgVtaW5vciICMAEiCQoHc2VydmljZSIMCgpwZWRlc3RyaWFuKIAgGmp4AgoFcGxhY2USFAilAxIGAAAB
        AQICGAEiBQmAEIAgEg4IrwMSAgADGAEiAwkKChoFY2xhc3MaBG5hbWUaBHJhbmsiCAoGc3VidXJiIgoKCEvDpHB5bMOkIgIwGCIJCgd2aWxsYW
        dlKIAg
        """,
    )
}
