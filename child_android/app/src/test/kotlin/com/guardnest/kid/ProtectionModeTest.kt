package com.guardnest.kid

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ProtectionModeTest {

    @Test
    fun lightUntilTurnedOff() = assertTrue(ProtectionMode.isLight("light", 0L, 1_000L))

    @Test
    fun timedLightExpires() {
        assertTrue(ProtectionMode.isLight("light", 2_000L, 1_000L))
        assertFalse(ProtectionMode.isLight("light", 1_000L, 1_000L))
    }

    @Test
    fun fullOrMissingIsNotLight() {
        assertFalse(ProtectionMode.isLight("full", 0L, 1_000L))
        assertFalse(ProtectionMode.isLight(null, 0L, 1_000L))
    }
}
