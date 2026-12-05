package com.guardnest.kid

/**
 * Finds which of a fixed list of terms occurs in a text, in one pass over the
 * text instead of one `contains` scan per term.
 *
 * Terms are bucketed by first character; at each position only the bucket for
 * that character is tried. The answer is the same as running the terms in list
 * order with `contains` and returning the first that hits, so callers that
 * report the matched word keep the word they used to get.
 */
class KeywordMatcher(terms: Iterable<String>) {

    private val ordered: List<String> = terms.toList()
    private val byFirstChar: Map<Char, IntArray>

    init {
        val buckets = HashMap<Char, MutableList<Int>>()
        ordered.forEachIndexed { i, t ->
            if (t.isNotEmpty()) buckets.getOrPut(t[0]) { ArrayList(2) }.add(i)
        }
        byFirstChar = buckets.mapValues { (_, v) -> v.toIntArray() }
    }

    val isEmpty: Boolean get() = ordered.isEmpty()

    /** The first term in list order that occurs anywhere in [text], or null. */
    fun firstMatch(text: String, wholeWords: Boolean = false): String? {
        if (ordered.isEmpty() || text.isEmpty()) return null
        var best = Int.MAX_VALUE
        val n = text.length
        var i = 0
        while (i < n) {
            val bucket = byFirstChar[text[i]]
            if (bucket != null) {
                for (idx in bucket) {
                    if (idx >= best) continue
                    val t = ordered[idx]
                    if (text.regionMatches(i, t, 0, t.length) &&
                        (!wholeWords || isWholeWord(text, i, i + t.length))
                    ) {
                        best = idx
                        if (best == 0) return ordered[0]
                    }
                }
            }
            i++
        }
        return if (best == Int.MAX_VALUE) null else ordered[best]
    }

    companion object {
        internal fun isWholeWord(text: String, start: Int, end: Int): Boolean =
            (start == 0 || !text[start - 1].isLetterOrDigit()) &&
                (end == text.length || !text[end].isLetterOrDigit())
    }
}
