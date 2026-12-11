package com.guardnest.kid

import org.junit.Assert.*
import org.junit.Test

class UsageAccumulatorTest {
    private val hour = 3_600_000L
    private val minute = 60_000L
    private val hours = LongArray(25) { it * hour }

    @Test
    fun `a session is split across the hours it spans`() {
        val acc = UsageAccumulator(hours)
        acc.resumed("app", 1 * hour + 50 * minute)
        acc.paused("app", 2 * hour + 20 * minute)
        assertEquals(30 * minute, acc.totals["app"])
        assertEquals(10 * minute, acc.hourly["app"]!![1])
        assertEquals(20 * minute, acc.hourly["app"]!![2])
        assertEquals(2 * hour + 20 * minute, acc.lastUsed["app"])
        assertEquals(1, acc.opens["app"])
    }

    @Test
    fun `screen off closes every open app`() {
        val acc = UsageAccumulator(hours)
        acc.resumed("a", 0)
        acc.resumed("b", 10 * minute)
        acc.closeAll(20 * minute)
        acc.paused("a", 8 * hour)
        assertEquals(20 * minute, acc.totals["a"])
        assertEquals(10 * minute, acc.totals["b"])
    }

    @Test
    fun `moving between screens of one app is not a new open`() {
        val acc = UsageAccumulator(hours)
        acc.resumed("app", 0)
        acc.paused("app", minute)
        acc.resumed("app", minute + 500)
        acc.paused("app", 2 * minute)
        acc.resumed("app", 10 * minute)
        acc.paused("app", 11 * minute)
        assertEquals(2, acc.opens["app"])
        assertEquals(3 * minute - 500, acc.totals["app"])
    }

    @Test
    fun `only time inside the window counts`() {
        // Window starts at 06:00 (e.g. after a history wipe) and ends at 07:00 (now).
        val acc = UsageAccumulator(hours, 6 * hour, 7 * hour)
        acc.resumed("app", 5 * hour)
        acc.paused("app", 8 * hour)
        assertEquals(hour, acc.totals["app"])
        assertEquals(hour, acc.hourly["app"]!![6])
        // The session began before the window, so no open is counted for today's window.
        assertNull(acc.opens["app"])
    }

    @Test
    fun `day map uses seconds and keeps the 24 hour buckets`() {
        val day = UsageDay("2026-12-11", 0, "Asia/Kolkata", 90 * minute,
            List(24) { if (it == 21) 90 * minute else 0L },
            listOf(AppDayUsage("com.whatsapp", "WhatsApp", 90 * minute, 4, 22 * hour, "social")))
        val map = day.toMap()
        assertEquals(5400L, map["totalSeconds"])
        assertEquals(24, (map["hourlySeconds"] as List<*>).size)
        assertEquals(5400L, (map["hourlySeconds"] as List<*>)[21])
        val app = (map["apps"] as List<*>).single() as Map<*, *>
        assertEquals("WhatsApp", app["appName"])
        assertEquals(4, app["opens"])
        assertEquals("social", app["category"])
    }
}
