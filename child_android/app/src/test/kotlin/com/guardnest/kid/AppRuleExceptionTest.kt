package com.guardnest.kid

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class AppRuleExceptionTest {
    private val game = "com.example.game"
    private val chat = "com.example.chat"
    private val own = "com.example.own"

    private fun rules(
        family: Set<String>,
        childBlocked: Set<String> = emptySet(),
        allowed: Set<String> = emptySet(),
    ) = ExplicitAppRulesSnapshot("family", "child")
        .withFamilySnapshot(family, confirmed = true)
        .withChildSnapshot(childBlocked, confirmed = true, allowed = allowed)

    @Test
    fun `a confirmed exception lifts the family block for this child only`() {
        val r = rules(setOf(game, chat), allowed = setOf(game))
        assertEquals(setOf(chat), r.blocked)
    }

    @Test
    fun `an exception never lifts the child's own block`() {
        val r = rules(setOf(game), childBlocked = setOf(own), allowed = setOf(game, own))
        assertEquals(setOf(own), r.blocked)
    }

    @Test
    fun `a cached snapshot cannot grant a new exception`() {
        val r = rules(setOf(game)).withChildSnapshot(emptySet(), confirmed = false, allowed = setOf(game))
        assertEquals(setOf(game), r.blocked)
    }

    @Test
    fun `a cached snapshot can withdraw an exception`() {
        val r = rules(setOf(game), allowed = setOf(game))
            .withChildSnapshot(emptySet(), confirmed = false, allowed = emptySet())
        assertEquals(setOf(game), r.blocked)
    }

    @Test
    fun `an unknown exception list keeps the family block`() {
        val r = ExplicitAppRulesSnapshot("family", "child")
            .withFamilySnapshot(setOf(game), confirmed = true)
            .withChildSnapshot(emptySet(), confirmed = false, allowed = setOf(game))
        assertEquals(setOf(game), r.blocked)
    }

    @Test
    fun `exceptions survive a restart`() {
        val saved = rules(setOf(game, chat), allowed = setOf(game))
        val restored = ExplicitAppRulesSnapshot.restore(
            "family", "child", saved.familyId, saved.childId,
            saved.familyBlocked, saved.childBlocked,
            saved.familyConfirmed, saved.childConfirmed,
            saved.suspensionCandidates, saved.childAllowed,
        )
        assertEquals(setOf(chat), restored.blocked)
        assertTrue(restored.complete)
    }

    @Test
    fun `an exception releases a previously suspended app`() {
        val r = rules(setOf(game), allowed = setOf(game))
        assertEquals(setOf(game), AppAccessPolicy.releasable(setOf(game), emptySet(), r))
    }
}
