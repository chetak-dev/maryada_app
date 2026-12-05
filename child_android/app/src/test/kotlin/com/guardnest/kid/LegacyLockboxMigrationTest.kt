package com.guardnest.kid

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LegacyLockboxMigrationTest {
    private val family = "family"
    private val child = "child"
    private val familyApp = "example.family.blocked"
    private val childApp = "example.child.blocked"
    private val ordinaryApp = "example.ordinary"
    private val bankingApp = "com.phonepe.app"

    private fun confirmed(
        familyBlocks: Set<String> = emptySet(),
        childBlocks: Set<String> = emptySet(),
    ) = ExplicitAppRulesSnapshot(family, child)
        .withFamilySnapshot(familyBlocks, confirmed = true)
        .withChildSnapshot(childBlocks, confirmed = true)

    private fun restart(
        rules: ExplicitAppRulesSnapshot,
        familyId: String = family,
        childId: String = child,
    ) = ExplicitAppRulesSnapshot.restore(
        familyId, childId, rules.familyId, rules.childId,
        rules.familyBlocked, rules.childBlocked,
        rules.familyConfirmed, rules.childConfirmed,
        rules.suspensionCandidates,
    )

    @Test
    fun `migration releases legacy set minus both explicit block scopes`() {
        val rules = confirmed(setOf(familyApp, bankingApp), setOf(childApp))
        val legacy = setOf(familyApp, childApp, bankingApp, ordinaryApp)
        var attempted = emptySet<String>()

        assertTrue(reconcileLegacySuspensions(rules, legacy) {
            attempted = it.toSet()
            true
        })
        assertEquals(setOf(ordinaryApp), attempted)
        assertEquals(setOf(familyApp, bankingApp, childApp), rules.blocked)
        assertEquals(setOf(familyApp, childApp, bankingApp, ordinaryApp), legacy)
    }

    @Test
    fun `no snapshots never authorize cleanup even for an empty legacy set`() {
        val rules = ExplicitAppRulesSnapshot(family, child)
        var called = false
        assertFalse(reconcileLegacySuspensions(rules, emptySet()) {
            called = true
            true
        })
        assertFalse(called)
        assertFalse(rules.complete)
    }

    @Test
    fun `only a family snapshot cannot release packages`() {
        val rules = ExplicitAppRulesSnapshot(family, child)
            .withFamilySnapshot(setOf(familyApp), confirmed = true)
        assertNull(rules.legacyReleaseCandidates(setOf(ordinaryApp, childApp)))
        assertEquals(setOf(familyApp), rules.blocked)
    }

    @Test
    fun `only a child snapshot cannot release packages`() {
        val rules = ExplicitAppRulesSnapshot(family, child)
            .withChildSnapshot(setOf(childApp), confirmed = true)
        assertNull(rules.legacyReleaseCandidates(setOf(ordinaryApp, familyApp)))
        assertEquals(setOf(childApp), rules.blocked)
    }

    @Test
    fun `two confirmed empty snapshots release only the recorded legacy set`() {
        val rules = confirmed()
        assertTrue(rules.complete)
        assertEquals(setOf(ordinaryApp), rules.legacyReleaseCandidates(setOf(ordinaryApp)))
        assertEquals(emptySet<String>(), rules.legacyReleaseCandidates(emptySet()))
    }

    @Test
    fun `an additional known parent block is never released`() {
        val rules = confirmed(setOf(familyApp))
        assertEquals(
            setOf(ordinaryApp),
            rules.legacyReleaseCandidates(
                setOf(familyApp, childApp, ordinaryApp), setOf(childApp),
            ),
        )
    }

    @Test
    fun `rejected release does not report migration success and remains retryable`() {
        val rules = confirmed(setOf(familyApp))
        val legacy = setOf(familyApp, ordinaryApp)
        val attempts = mutableListOf<Set<String>>()
        assertFalse(reconcileLegacySuspensions(rules, legacy) {
            attempts.add(it.toSet())
            false
        })
        assertTrue(reconcileLegacySuspensions(rules, legacy) {
            attempts.add(it.toSet())
            true
        })
        assertEquals(listOf(setOf(ordinaryApp), setOf(ordinaryApp)), attempts)
        assertEquals(setOf(familyApp, ordinaryApp), legacy)
    }

    @Test
    fun `all legacy packages still blocked require no unsuspension call`() {
        var called = false
        assertTrue(reconcileLegacySuspensions(confirmed(setOf(bankingApp)), setOf(bankingApp)) {
            called = true
            false
        })
        assertFalse(called)
    }

    @Test
    fun `trusted persisted rules retain explicit blocks and allow offline cleanup`() {
        val restored = restart(confirmed(setOf(familyApp, bankingApp), setOf(childApp)))
        assertTrue(restored.complete)
        assertEquals(setOf(familyApp, bankingApp, childApp), restored.blocked)
        assertEquals(
            setOf(ordinaryApp),
            restored.legacyReleaseCandidates(setOf(familyApp, bankingApp, childApp, ordinaryApp)),
        )
    }

    @Test
    fun `one refreshed scope cannot erase the other persisted scope`() {
        val restored = restart(confirmed(setOf(familyApp), setOf(childApp)))
            .withFamilySnapshot(emptySet(), confirmed = true)
        assertEquals(setOf(childApp), restored.blocked)
        assertEquals(setOf(familyApp), restored.legacyReleaseCandidates(setOf(familyApp, childApp)))
    }

    @Test
    fun `cached empty snapshots do not erase persisted parent blocks`() {
        val restored = restart(confirmed(setOf(familyApp), setOf(childApp)))
            .withFamilySnapshot(emptySet(), confirmed = false)
            .withChildSnapshot(emptySet(), confirmed = false)
        assertEquals(setOf(familyApp, childApp), restored.blocked)
        assertTrue(restored.complete)
    }

    @Test
    fun `cached positive blocks survive restart but cannot authorize migration alone`() {
        val cached = ExplicitAppRulesSnapshot(family, child)
            .withFamilySnapshot(setOf(familyApp), confirmed = false)
            .withChildSnapshot(setOf(childApp), confirmed = false)
        val restored = restart(cached)
        assertEquals(setOf(familyApp, childApp), restored.blocked)
        assertFalse(restored.complete)
        assertNull(restored.legacyReleaseCandidates(setOf(ordinaryApp)))
    }

    @Test
    fun `a cached empty unknown scope remains unknown after restart`() {
        val partial = ExplicitAppRulesSnapshot(family, child)
            .withFamilySnapshot(setOf(familyApp), confirmed = true)
            .withChildSnapshot(emptySet(), confirmed = false)
        assertFalse(restart(partial).complete)
        assertEquals(setOf(familyApp), restart(partial).blocked)
        assertTrue(restart(partial).withChildSnapshot(emptySet(), confirmed = true).complete)
    }

    @Test
    fun `rules from another family or child are not trusted or enforced`() {
        val saved = confirmed(setOf(familyApp), setOf(childApp))
            .copy(suspensionCandidates = setOf(ordinaryApp))
        for (restored in listOf(
            restart(saved, familyId = "other-family"),
            restart(saved, childId = "other-child"),
            restart(saved, familyId = ""),
            restart(saved, childId = ""),
        )) {
            assertFalse(restored.complete)
            assertEquals(emptySet<String>(), restored.blocked)
            assertEquals(emptySet<String>(), restored.suspensionCandidates)
        }
    }

    @Test
    fun `missing stored scope is not a trustworthy empty rule snapshot`() {
        val restored = ExplicitAppRulesSnapshot.restore(
            family, child, family, child, setOf(familyApp), null,
            familyConfirmed = true, childConfirmed = true,
        )
        assertFalse(restored.complete)
        assertFalse(restored.childConfirmed)
        assertNull(restored.legacyReleaseCandidates(setOf(ordinaryApp)))
    }

    @Test
    fun `pending unsuspensions survive restart without becoming parent blocks`() {
        val rules = confirmed(setOf(familyApp), setOf(childApp))
            .copy(suspensionCandidates = setOf(familyApp, childApp, ordinaryApp))
        val restored = restart(rules)
        assertEquals(setOf(familyApp, childApp), restored.blocked)
        assertEquals(setOf(ordinaryApp), restored.suspensionCandidates - restored.blocked)
    }

    @Test
    fun `snapshots defensively copy externally mutable package sets`() {
        val packages = mutableSetOf(familyApp, bankingApp)
        val rules = confirmed(packages)
        packages.clear()
        assertEquals(setOf(familyApp, bankingApp), rules.blocked)
        val persisted = mutableSetOf(childApp, ordinaryApp)
        val restored = ExplicitAppRulesSnapshot.restore(
            family, child, family, child, persisted, emptySet(),
            familyConfirmed = true, childConfirmed = true,
        )
        persisted.clear()
        assertEquals(setOf(childApp, ordinaryApp), restored.blocked)
    }
}