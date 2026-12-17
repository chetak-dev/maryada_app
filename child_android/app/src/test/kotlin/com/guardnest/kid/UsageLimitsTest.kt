package com.guardnest.kid

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class UsageLimitsTest {

    private fun min(m: Int) = m * 60_000L

    @Test
    fun noLimitsNeverLock() {
        val v = UsageLimits.evaluate(0, emptyMap(), mapOf("a" to min(600)))
        assertFalse(v.totalReached)
        assertTrue(v.overApps.isEmpty())
    }

    @Test
    fun totalLimitCountsAllApps() {
        val used = mapOf("a" to min(70), "b" to min(50))
        assertTrue(UsageLimits.evaluate(120, emptyMap(), used).totalReached)
        assertFalse(UsageLimits.evaluate(121, emptyMap(), used).totalReached)
    }

    @Test
    fun appLimitOnlyLocksThatApp() {
        val v = UsageLimits.evaluate(0, mapOf("yt" to 30, "wa" to 60), mapOf("yt" to min(31), "wa" to min(10)))
        assertEquals(setOf("yt"), v.overApps)
    }

    @Test
    fun mergeKeepsStricterNonZeroLimit() {
        val merged = UsageLimits.merge(mapOf("a" to 60, "b" to 0, "c" to 30), mapOf("a" to 15, "c" to 0, "d" to 45))
        assertEquals(mapOf("a" to 15, "c" to 30, "d" to 45), merged)
    }

    @Test
    fun describeFormatsHours() {
        assertEquals("2 h", UsageLimits.describe(120))
        assertEquals("1 h 30 min", UsageLimits.describe(90))
        assertEquals("45 min", UsageLimits.describe(45))
    }
}
