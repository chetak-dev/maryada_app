package com.guardnest.kid

import org.junit.Assert.*
import org.junit.Test

class HistoryMergeTest {
    private fun call(at: Long, number: String = "+91$at") = mapOf<String, Any?>("at" to at, "number" to number, "type" to 1)

    private fun merge(previous: List<Map<String, Any?>>, current: List<Map<String, Any?>>, complete: Boolean, cap: Int = 100) =
        HistoryMerge.merge(previous, current, HistoryMerge::callKey, complete, cap)

    @Test
    fun `a call deleted on the phone stays and is flagged`() {
        val previous = listOf(call(30), call(20), call(10))
        val out = merge(previous, listOf(call(30), call(10)), complete = true)
        assertEquals(listOf(30L, 20L, 10L), out.map { it["at"] })
        assertEquals(true, out[1][HistoryMerge.DELETED])
        assertNull(out[0][HistoryMerge.DELETED])
    }

    @Test
    fun `clearing the whole log keeps every reported call`() {
        val out = merge(listOf(call(20), call(10)), emptyList(), complete = true)
        assertEquals(2, out.size)
        assertTrue(out.all { it[HistoryMerge.DELETED] == true })
    }

    @Test
    fun `calls that only fell off a full read are not called deleted`() {
        // The read is capped at 3: call 10 is still on the phone, just older than the window,
        // while call 25 sits inside the window and is gone, so it was deleted.
        val out = merge(listOf(call(30), call(25), call(10)), listOf(call(40), call(30), call(20)), complete = false)
        assertEquals(listOf(40L, 30L, 25L, 20L, 10L), out.map { it["at"] })
        assertEquals(true, out[2][HistoryMerge.DELETED])
        assertNull(out[4][HistoryMerge.DELETED])
    }

    @Test
    fun `merged history is newest first and capped`() {
        val out = merge(listOf(call(5), call(4)), listOf(call(6), call(3)), complete = true, cap = 3)
        assertEquals(listOf(6L, 5L, 4L), out.map { it["at"] })
    }

    @Test
    fun `firestore lists are read with string keys`() {
        val raw = listOf(mapOf("at" to 1L, "number" to "x"), "junk")
        assertEquals(listOf(mapOf<String, Any?>("at" to 1L, "number" to "x")), HistoryMerge.fromFirestore(raw))
    }
}
