package com.guardnest.kid

import java.util.Locale

// Coordinates playback ownership between media sessions and on-screen capture.
object YoutubeWatch {

    @Volatile
    var mediaTickAt: Long = 0L

    @Volatile
    var sessionBound: Boolean = false

    @Volatile
    var mediaPlayingAt: Long = 0L

    @Volatile
    var mediaTitle: String? = null
        private set

    private const val FRESH_MS = 12_000L
    private val whitespace = Regex("\\s+")

    // A new title cannot inherit the previous video's playing timestamp.
    fun updateMediaTitle(title: String?) {
        val next = title?.trim()?.takeIf { it.length >= 2 }
        if (next != mediaTitle || next == null) mediaPlayingAt = 0L
        mediaTitle = next
    }

    fun mediaActive(now: Long = System.currentTimeMillis()): Boolean =
        sessionBound && mediaPlayingAt > 0L && now - mediaPlayingAt in 0L until FRESH_MS

    // Do not defer an unrelated preview to a retained watch-page session.
    fun covers(title: String, now: Long = System.currentTimeMillis()): Boolean {
        val current = mediaTitle ?: return false
        return mediaActive(now) && title.isNotBlank() && titleKey(title) == titleKey(current)
    }

    private fun titleKey(title: String): String =
        title.trim().lowercase(Locale.ROOT).replace(whitespace, " ")
}
