package com.guardnest.kid

// Only consecutive, visible playback observations can earn preview time.
class YoutubePreviewTracker(
    private val minWatchedMs: Long = MIN_WATCHED_MS,
    private val maxGapMs: Long = MAX_GAP_MS,
) {
    enum class Evidence { NONE, PLAYING_CONTROL, PLAYHEAD, PAUSED }

    data class Credit(
        val title: String,
        val channel: String,
        val addMs: Long,
        val first: Boolean,
    )

    private var title: String? = null
    private var channel = ""
    private var lastAt: Long? = null
    private var lastEvidence = Evidence.NONE
    private var lastPosition: Double? = null
    private var watchedMs = 0L
    private var shippedMs = 0L

    init {
        require(minWatchedMs > 0L)
        require(maxGapMs > 0L)
    }

    fun reset() {
        title = null
        channel = ""
        lastAt = null
        lastEvidence = Evidence.NONE
        lastPosition = null
        watchedMs = 0L
        shippedMs = 0L
    }

    fun observe(
        title: String?,
        channel: String,
        timestampMs: Long,
        evidence: Evidence,
        position: Double? = null,
        visible: Boolean = true,
        mediaCovers: Boolean = false,
    ): Credit? {
        val nextTitle = title?.trim().orEmpty()
        val nextChannel = channel.trim()
        val nextPosition = position?.takeIf { it.isFinite() && it >= 0.0 }
        if (!visible || mediaCovers || nextTitle.length < 3 || timestampMs < 0L ||
            evidence == Evidence.NONE || evidence == Evidence.PAUSED ||
            (evidence == Evidence.PLAYHEAD && nextPosition == null)
        ) {
            reset()
            return null
        }

        val sameVideo = nextTitle == this.title && nextChannel == this.channel
        val previousAt = lastAt
        if (sameVideo && previousAt == timestampMs) return null
        val elapsed = previousAt?.let { timestampMs - it } ?: 0L
        val previousPosition = lastPosition
        val advancing = nextPosition != null && previousPosition != null &&
            nextPosition > previousPosition
        val playingControls = evidence == Evidence.PLAYING_CONTROL &&
            lastEvidence == Evidence.PLAYING_CONTROL
        val confirmed = sameVideo && previousAt != null && elapsed in 1..maxGapMs &&
            (playingControls || advancing)

        if (!confirmed) reset()
        this.title = nextTitle
        this.channel = nextChannel
        lastAt = timestampMs
        lastEvidence = evidence
        lastPosition = nextPosition
        if (!confirmed) return null

        watchedMs += elapsed
        if (watchedMs < minWatchedMs) return null
        val credit = Credit(nextTitle, nextChannel, watchedMs - shippedMs, shippedMs == 0L)
        shippedMs = watchedMs
        return credit
    }

    companion object {
        // Matches the existing history threshold without depending on Android.
        const val MIN_WATCHED_MS = 20_000L
        const val MAX_GAP_MS = 5_000L
    }
}