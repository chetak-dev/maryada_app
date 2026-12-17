package com.guardnest.kid

/**
 * Merges what the phone holds now with what was already reported, so deleting
 * a call or SMS on the phone cannot erase it from the guardian's copy. Entries
 * that vanished from the phone stay, marked `deletedOnPhone`.
 */
internal object HistoryMerge {
    const val DELETED = "deletedOnPhone"

    /**
     * [previous] and [current] are newest-first upload maps carrying a numeric "at".
     * [phoneComplete] is true when [current] is the phone's whole log (shorter than
     * the read limit); otherwise only entries newer than its oldest can be judged
     * deleted, since older ones may simply have fallen off the read.
     */
    fun merge(
        previous: List<Map<String, Any?>>,
        current: List<Map<String, Any?>>,
        key: (Map<String, Any?>) -> String,
        phoneComplete: Boolean,
        cap: Int,
    ): List<Map<String, Any?>> {
        val currentKeys = current.mapTo(HashSet(), key)
        val oldestCurrent = current.minOfOrNull { at(it) } ?: Long.MAX_VALUE
        val kept = previous.filter { key(it) !in currentKeys }.map { old ->
            val deleted = old[DELETED] == true || phoneComplete || at(old) >= oldestCurrent
            if (deleted && old[DELETED] != true) old + (DELETED to true) else old
        }
        return (current + kept).sortedByDescending { at(it) }.take(cap)
    }

    private fun at(m: Map<String, Any?>): Long = (m["at"] as? Number)?.toLong() ?: 0L

    /** Firestore hands arrays back as lists of maps with untyped keys. */
    fun fromFirestore(value: Any?): List<Map<String, Any?>> =
        (value as? List<*>)?.mapNotNull { item ->
            (item as? Map<*, *>)?.entries?.associate { (k, v) -> k.toString() to v }
        }.orEmpty()

    fun callKey(m: Map<String, Any?>) = "${m["at"]}|${m["number"]}"

    fun smsKey(m: Map<String, Any?>) = "${m["at"]}|${m["address"]}|${m["type"]}"
}
