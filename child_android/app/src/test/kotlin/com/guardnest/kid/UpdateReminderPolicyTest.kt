package com.guardnest.kid

import com.guardnest.kid.UpdateReminderPolicy.State
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class UpdateReminderPolicyTest {
    private val now = 1_800_000_000_000L
    private val hour = 60L * 60 * 1000

    @Test
    fun `first automatic check is due`() {
        assertTrue(UpdateReminderPolicy.autoCheckDue(now, null))
    }

    @Test
    fun `automatic checks respect the persisted three hour boundary`() {
        assertFalse(UpdateReminderPolicy.autoCheckDue(now + 3 * hour - 1, now))
        assertTrue(UpdateReminderPolicy.autoCheckDue(now + 3 * hour, now))
    }

    @Test
    fun `restoring a check timestamp does not start a new rate limit window`() {
        val persisted = now
        assertFalse(UpdateReminderPolicy.autoCheckDue(now + hour, persisted))
        assertTrue(UpdateReminderPolicy.autoCheckDue(now + 4 * hour, persisted))
    }

    @Test
    fun `first pending reminder is due`() {
        assertTrue(UpdateReminderPolicy.reminderDue(now, null))
    }

    @Test
    fun `reminders cannot alert twice inside six hours`() {
        assertFalse(UpdateReminderPolicy.reminderDue(now, now))
        assertFalse(UpdateReminderPolicy.reminderDue(now + 6 * hour - 1, now))
        assertTrue(UpdateReminderPolicy.reminderDue(now + 6 * hour, now))
    }

    @Test
    fun `a restored reminder timestamp prevents a process restart alert`() {
        val persisted = now
        assertFalse(UpdateReminderPolicy.reminderDue(now + hour, persisted))
        assertTrue(UpdateReminderPolicy.reminderDue(now + 12 * hour, persisted))
    }

    @Test
    fun `backward clock changes do not unlock checks reminders or installs`() {
        assertFalse(UpdateReminderPolicy.autoCheckDue(now - hour, now))
        assertFalse(UpdateReminderPolicy.reminderDue(now - hour, now))
        assertFalse(UpdateReminderPolicy.automaticInstallDue(now - hour, now, 1, true, State.FAILED))
    }

    @Test
    fun `an epoch timestamp is not confused with no previous check`() {
        assertFalse(UpdateReminderPolicy.autoCheckDue(1, 0))
        assertFalse(UpdateReminderPolicy.reminderDue(1, 0))
    }

    @Test
    fun `a newer published build is available`() {
        assertTrue(UpdateReminderPolicy.isUpdateAvailable(41, 42))
        assertFalse(UpdateReminderPolicy.shouldClearPending(41, 42))
    }

    @Test
    fun `same version is not an update and clears pending state`() {
        assertFalse(UpdateReminderPolicy.isUpdateAvailable(42, 42))
        assertTrue(UpdateReminderPolicy.shouldClearPending(42, 42))
    }

    @Test
    fun `an installed build newer than the target clears pending state`() {
        assertFalse(UpdateReminderPolicy.isUpdateAvailable(43, 42))
        assertTrue(UpdateReminderPolicy.shouldClearPending(43, 42))
    }

    @Test
    fun `a missing installed version cannot clear a known pending update`() {
        assertFalse(UpdateReminderPolicy.shouldClearPending(null, 42))
    }

    @Test
    fun `an explicitly disabled manifest clears even when installed version is unknown`() {
        assertTrue(UpdateReminderPolicy.shouldClearPending(null, 42, enabled = false))
        assertTrue(UpdateReminderPolicy.shouldClearPending(41, 42, enabled = false))
    }

    @Test
    fun `nonpositive published versions are never updates`() {
        assertFalse(UpdateReminderPolicy.isUpdateAvailable(0, 0))
        assertFalse(UpdateReminderPolicy.isUpdateAvailable(0, -1))
    }

    @Test
    fun `ordinary devices never start background installs`() {
        for (state in State.values()) {
            assertFalse(UpdateReminderPolicy.automaticInstallDue(now, null, 0, false, state))
        }
    }

    @Test
    fun `a device owner can attempt its first available update`() {
        assertTrue(UpdateReminderPolicy.automaticInstallDue(now, null, 0, true, State.AVAILABLE))
    }

    @Test
    fun `device owner attempts back off for six twelve then at most twenty four hours`() {
        assertEquals(6 * hour, UpdateReminderPolicy.automaticAttemptInterval(1))
        assertEquals(12 * hour, UpdateReminderPolicy.automaticAttemptInterval(2))
        assertEquals(24 * hour, UpdateReminderPolicy.automaticAttemptInterval(3))
        assertEquals(24 * hour, UpdateReminderPolicy.automaticAttemptInterval(Int.MAX_VALUE))
        assertEquals(6 * hour, UpdateReminderPolicy.automaticAttemptInterval(-1))
    }

    @Test
    fun `persisted install attempts enforce exact retry boundaries`() {
        for (count in 1..4) {
            val interval = UpdateReminderPolicy.automaticAttemptInterval(count)
            assertFalse(UpdateReminderPolicy.automaticInstallDue(now + interval - 1, now, count, true, State.FAILED))
            assertTrue(UpdateReminderPolicy.automaticInstallDue(now + interval, now, count, true, State.FAILED))
        }
    }

    @Test
    fun `in progress or confirmation required installs are never auto repeated`() {
        for (state in listOf(State.DOWNLOADING, State.INSTALLING, State.ACTION_REQUIRED)) {
            assertFalse(UpdateReminderPolicy.automaticInstallDue(now + 72 * hour, now, 1, true, state))
            assertFalse(UpdateReminderPolicy.automaticInstallDue(now, null, 0, true, state))
        }
    }

    @Test
    fun `interrupted downloads recover as failed without pretending completion`() {
        assertEquals(State.FAILED, UpdateReminderPolicy.recoverState(State.DOWNLOADING, now, now, workerActive = false))
        assertEquals(State.DOWNLOADING, UpdateReminderPolicy.recoverState(State.DOWNLOADING, now, now, workerActive = true))
    }

    @Test
    fun `installation recovery waits for its timeout while system results may arrive`() {
        assertEquals(State.INSTALLING, UpdateReminderPolicy.recoverState(State.INSTALLING, now + hour - 1, now, false))
        assertEquals(State.FAILED, UpdateReminderPolicy.recoverState(State.INSTALLING, now + hour, now, false))
        assertEquals(State.INSTALLING, UpdateReminderPolicy.recoverState(State.INSTALLING, now + hour, now, true))
        assertEquals(State.INSTALLING, UpdateReminderPolicy.recoverState(State.INSTALLING, now - hour, now, false))
    }

    @Test
    fun `waiting for user action does not time out into an automatic retry`() {
        assertEquals(State.ACTION_REQUIRED, UpdateReminderPolicy.recoverState(State.ACTION_REQUIRED, now + 72 * hour, now, false))
    }
}