package com.guardnest.kid

import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

class YoutubePreviewTrackerTest {
    private val video = "A real preview title"
    private val channel = "@channel"

    @Before
    @After
    fun resetMediaOwnership() {
        YoutubeWatch.sessionBound = false
        YoutubeWatch.updateMediaTitle(null)
        YoutubeWatch.mediaTickAt = 0L
    }

    private fun poll(
        tracker: YoutubePreviewTracker,
        at: Long,
        title: String? = video,
        channel: String = this.channel,
        evidence: YoutubePreviewTracker.Evidence = YoutubePreviewTracker.Evidence.PLAYING_CONTROL,
        position: Double? = null,
        visible: Boolean = true,
        mediaCovers: Boolean = false,
    ) = tracker.observe(title, channel, at, evidence, position, visible, mediaCovers)

    @Test
    fun `static thumbnail dwell and mute-only observations earn zero`() {
        val tracker = YoutubePreviewTracker()
        for (at in 0L..120_000L step 2_000L) {
            assertNull(poll(tracker, at, evidence = YoutubePreviewTracker.Evidence.NONE))
        }
    }

    @Test
    fun `a visible but stationary playhead earns zero`() {
        val tracker = YoutubePreviewTracker()
        for (at in 0L..120_000L step 2_000L) {
            assertNull(poll(tracker, at, evidence = YoutubePreviewTracker.Evidence.PLAYHEAD, position = 12.0))
        }
    }

    @Test
    fun `playing control ships at threshold then only new intervals`() {
        val tracker = YoutubePreviewTracker()
        for (at in 0L..18_000L step 2_000L) assertNull(poll(tracker, at))
        val first = poll(tracker, 20_000L)!!
        assertEquals(video, first.title)
        assertEquals(channel, first.channel)
        assertEquals(YoutubePreviewTracker.MIN_WATCHED_MS, first.addMs)
        assertTrue(first.first)
        val next = poll(tracker, 22_000L)!!
        assertEquals(2_000L, next.addMs)
        assertFalse(next.first)
        assertEquals(2_000L, poll(tracker, 24_000L)!!.addMs)
    }

    @Test
    fun `advancing range polls capture playback without accessibility events`() {
        val tracker = YoutubePreviewTracker()
        val credits = (0L..24_000L step 2_000L).mapNotNull { at ->
            poll(tracker, at, evidence = YoutubePreviewTracker.Evidence.PLAYHEAD, position = at / 1_000.0)
        }
        assertEquals(listOf(20_000L, 2_000L, 2_000L), credits.map { it.addMs })
        assertEquals(listOf(true, false, false), credits.map { it.first })
        assertEquals(24_000L, credits.sumOf { it.addMs })
    }

    @Test
    fun `title change drops the previous unreported watch time`() {
        val tracker = YoutubePreviewTracker()
        for (at in 0L..18_000L step 2_000L) assertNull(poll(tracker, at))
        for (at in 20_000L..38_000L step 2_000L) {
            assertNull(poll(tracker, at, title = "Another video"))
        }
        val credit = poll(tracker, 40_000L, title = "Another video")!!
        assertEquals("Another video", credit.title)
        assertEquals(20_000L, credit.addMs)
    }

    @Test
    fun `same title from a different channel starts a new interval`() {
        val tracker = YoutubePreviewTracker()
        for (at in 0L..18_000L step 2_000L) assertNull(poll(tracker, at))
        for (at in 20_000L..38_000L step 2_000L) {
            assertNull(poll(tracker, at, channel = "@other"))
        }
        val credit = poll(tracker, 40_000L, channel = "@other")!!
        assertEquals("@other", credit.channel)
        assertEquals(20_000L, credit.addMs)
    }

    @Test
    fun `paused observations earn zero and resume never credits the gap`() {
        val tracker = YoutubePreviewTracker()
        for (at in 0L..18_000L step 2_000L) assertNull(poll(tracker, at))
        for (at in 20_000L..60_000L step 2_000L) {
            assertNull(poll(tracker, at, evidence = YoutubePreviewTracker.Evidence.PAUSED, position = at.toDouble()))
        }
        for (at in 62_000L..80_000L step 2_000L) assertNull(poll(tracker, at))
        assertEquals(20_000L, poll(tracker, 82_000L)!!.addMs)
    }

    @Test
    fun `missing playback evidence discards partial time before resume`() {
        val tracker = YoutubePreviewTracker()
        for (at in 0L..18_000L step 2_000L) assertNull(poll(tracker, at))
        assertNull(poll(tracker, 20_000L, evidence = YoutubePreviewTracker.Evidence.NONE))
        for (at in 22_000L..40_000L step 2_000L) assertNull(poll(tracker, at))
        assertEquals(20_000L, poll(tracker, 42_000L)!!.addMs)
    }

    @Test
    fun `screen off resets partial playback even if controls remain cached`() {
        val tracker = YoutubePreviewTracker()
        for (at in 0L..18_000L step 2_000L) assertNull(poll(tracker, at))
        assertNull(poll(tracker, 20_000L, visible = false))
        for (at in 40_000L..58_000L step 2_000L) assertNull(poll(tracker, at))
        assertEquals(20_000L, poll(tracker, 60_000L)!!.addMs)
    }

    @Test
    fun `scrolling a video out and back cannot keep its old partial time`() {
        val tracker = YoutubePreviewTracker()
        for (at in 0L..18_000L step 2_000L) assertNull(poll(tracker, at))
        assertNull(poll(tracker, 20_000L, title = null, visible = false))
        for (at in 22_000L..40_000L step 2_000L) assertNull(poll(tracker, at))
        assertEquals(20_000L, poll(tracker, 42_000L)!!.addMs)
    }

    @Test
    fun `explicit unbind or foreground reset clears every playback baseline`() {
        val tracker = YoutubePreviewTracker()
        for (at in 0L..18_000L step 2_000L) {
            assertNull(poll(tracker, at, evidence = YoutubePreviewTracker.Evidence.PLAYHEAD, position = at.toDouble()))
        }
        tracker.reset()
        for (at in 20_000L..38_000L step 2_000L) {
            assertNull(poll(tracker, at, evidence = YoutubePreviewTracker.Evidence.PLAYHEAD, position = at.toDouble()))
        }
        val credit = poll(tracker, 40_000L, evidence = YoutubePreviewTracker.Evidence.PLAYHEAD, position = 40_000.0)!!
        assertEquals(20_000L, credit.addMs)
        assertTrue(credit.first)
    }

    @Test
    fun `long gaps reset instead of clamping or seeding invented time`() {
        val tracker = YoutubePreviewTracker()
        for (at in 0L..18_000L step 2_000L) assertNull(poll(tracker, at))
        for (at in 50_000L..68_000L step 2_000L) assertNull(poll(tracker, at))
        assertEquals(20_000L, poll(tracker, 70_000L)!!.addMs)
    }

    @Test
    fun `duplicate timestamps cannot ship the threshold twice`() {
        val tracker = YoutubePreviewTracker()
        for (at in 0L..18_000L step 2_000L) assertNull(poll(tracker, at))
        assertEquals(20_000L, poll(tracker, 20_000L)!!.addMs)
        assertNull(poll(tracker, 20_000L))
        assertEquals(2_000L, poll(tracker, 22_000L)!!.addMs)
        assertNull(poll(tracker, 22_000L))
    }

    @Test
    fun `no readable title means no capture regardless of controls`() {
        val tracker = YoutubePreviewTracker()
        for (title in listOf(null, "", " ", "ab")) {
            for (at in 0L..30_000L step 2_000L) assertNull(poll(tracker, at, title = title))
        }
    }

    @Test
    fun `invalid playhead positions are not playback evidence`() {
        val tracker = YoutubePreviewTracker()
        for (position in listOf(null, Double.NaN, Double.POSITIVE_INFINITY, -1.0)) {
            for (at in 0L..30_000L step 2_000L) {
                assertNull(poll(tracker, at, evidence = YoutubePreviewTracker.Evidence.PLAYHEAD, position = position))
            }
        }
    }

    @Test
    fun `a backward or stationary playhead resets accumulated evidence`() {
        for (stoppedAt in listOf(18.0, 0.0)) {
            val tracker = YoutubePreviewTracker()
            for (at in 0L..18_000L step 2_000L) {
                assertNull(poll(tracker, at, evidence = YoutubePreviewTracker.Evidence.PLAYHEAD, position = at / 1_000.0))
            }
            assertNull(poll(tracker, 20_000L, evidence = YoutubePreviewTracker.Evidence.PLAYHEAD, position = stoppedAt))
            assertNull(poll(tracker, 22_000L, evidence = YoutubePreviewTracker.Evidence.PLAYHEAD, position = stoppedAt + 2))
        }
    }

    @Test
    fun `a fresh unrelated media title does not hide a playing feed preview`() {
        val tracker = YoutubePreviewTracker()
        YoutubeWatch.sessionBound = true
        YoutubeWatch.updateMediaTitle("An old watch-page video")
        val credits = (0L..22_000L step 2_000L).mapNotNull { at ->
            val wallTime = 100_000L + at
            YoutubeWatch.mediaPlayingAt = wallTime
            assertTrue(YoutubeWatch.mediaActive(wallTime))
            val covered = YoutubeWatch.covers(video, wallTime)
            assertFalse(covered)
            poll(tracker, at, mediaCovers = covered)
        }
        assertEquals(listOf(20_000L, 2_000L), credits.map { it.addMs })
    }

    @Test
    fun `a stale same-title session does not suppress actual preview evidence`() {
        val tracker = YoutubePreviewTracker()
        YoutubeWatch.sessionBound = true
        YoutubeWatch.updateMediaTitle(video)
        YoutubeWatch.mediaPlayingAt = 1_000L
        val credits = (0L..20_000L step 2_000L).mapNotNull { at ->
            val covered = YoutubeWatch.covers(video, 20_000L + at)
            assertFalse(covered)
            poll(tracker, at, mediaCovers = covered)
        }
        assertEquals(listOf(20_000L), credits.map { it.addMs })
    }

    @Test
    fun `the current same-title playing session gets no extra accessibility credit`() {
        val tracker = YoutubePreviewTracker()
        YoutubeWatch.sessionBound = true
        YoutubeWatch.updateMediaTitle("  A REAL   preview title  ")
        for (at in 0L..60_000L step 2_000L) {
            val wallTime = 100_000L + at
            YoutubeWatch.mediaPlayingAt = wallTime
            val covered = YoutubeWatch.covers(video, wallTime)
            assertTrue(covered)
            assertNull(poll(tracker, at, mediaCovers = covered))
        }
    }

    @Test
    fun `media takeover discards partial accessibility time before handback`() {
        val tracker = YoutubePreviewTracker()
        for (at in 0L..18_000L step 2_000L) assertNull(poll(tracker, at))
        YoutubeWatch.sessionBound = true
        YoutubeWatch.updateMediaTitle(video)
        YoutubeWatch.mediaPlayingAt = 100_000L
        assertNull(poll(tracker, 20_000L, mediaCovers = YoutubeWatch.covers(video, 100_000L)))
        YoutubeWatch.mediaPlayingAt = 0L
        assertFalse(YoutubeWatch.covers(video, 102_000L))
        for (at in 22_000L..40_000L step 2_000L) assertNull(poll(tracker, at))
        assertEquals(20_000L, poll(tracker, 42_000L)!!.addMs)
    }

    @Test
    fun `new or missing metadata cannot inherit the last title's freshness`() {
        YoutubeWatch.sessionBound = true
        YoutubeWatch.updateMediaTitle(video)
        YoutubeWatch.mediaPlayingAt = 100_000L
        assertTrue(YoutubeWatch.covers(video, 100_001L))
        YoutubeWatch.updateMediaTitle("A different video")
        assertFalse(YoutubeWatch.covers("A different video", 100_001L))
        assertFalse(YoutubeWatch.covers(video, 100_001L))
        YoutubeWatch.mediaPlayingAt = 100_002L
        assertTrue(YoutubeWatch.covers("A different video", 100_002L))
        YoutubeWatch.updateMediaTitle(null)
        assertFalse(YoutubeWatch.covers("A different video", 100_003L))
    }

    @Test
    fun `media coverage requires a bound session and a nonfuture fresh timestamp`() {
        YoutubeWatch.updateMediaTitle(video)
        YoutubeWatch.mediaPlayingAt = 100_000L
        assertFalse(YoutubeWatch.covers(video, 100_001L))
        YoutubeWatch.sessionBound = true
        assertFalse(YoutubeWatch.covers(video, 99_999L))
        assertTrue(YoutubeWatch.covers(video, 111_999L))
        assertFalse(YoutubeWatch.covers(video, 112_000L))
    }
}