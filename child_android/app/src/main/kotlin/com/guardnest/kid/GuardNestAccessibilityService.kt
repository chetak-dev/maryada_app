package com.guardnest.kid

import android.accessibilityservice.AccessibilityService
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Rect
import android.net.ConnectivityManager
import android.os.Build
import androidx.annotation.RequiresApi
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.view.Display
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import android.widget.Toast
import com.google.firebase.firestore.FirebaseFirestore
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import java.util.Calendar
import java.util.Locale

object AccessibilityController {
    @Volatile
    var service: android.accessibilityservice.AccessibilityService? = null

    fun isRunning(): Boolean = service != null

    /** Turns off GuardNest's accessibility service. Returns true if it acted. */
    fun disable(): Boolean {
        val s = service ?: return false
        return try {
            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.N) {
                s.disableSelf()
                service = null
                true
            } else {
                false
            }
        } catch (_: Exception) {
            false
        }
    }
}

/**
 * Jobs, all without Device Owner:
 *
 *  1. App blocking — if the foreground app is on the parent's blocked list, the
 *     child is bounced back to the home screen.
 *  2. Web history — for browser apps, the current address-bar URL is read.
 *  3. Chat capture — WhatsApp on-screen message text.
 *  4. Anti-tamper — while linked, if the child opens the "deactivate device
 *     admin" or app-uninstall screen for GuardNest, they're bounced out (Back),
 *     so protection can't be removed until the parent unlinks the device.
 *
 * The child grants this in Settings > Accessibility (there's no runtime dialog).
 */
class GuardNestAccessibilityService : AccessibilityService() {

    private val browserSession = BrowserPageSession()
    private var serviceConnected = false
    private data class BrowserView(val page: BrowserPage, val roots: List<AccessibilityNodeInfo>)

    private var lastToast = 0L
    private var lastTamperToast = 0L
    private var lastPairingVerify = 0L
    private var lastLockToast = 0L
    private var lastBlockPageAt = 0L
    private var lastShot = 0L
    @Volatile private var shotInFlight = false
    // Coalesces the per-event browser guards; a loading page fires content
    // changes far faster than the tree is worth re-reading.
    private var lastBrowserGuard = 0L
    private var lastChatCapture = 0L
    private var lastYtCapture = 0L
    // The address-bar view id that actually worked for a given browser.
    private val urlBarIdCache = mutableMapOf<String, String>()
    // YouTube watch-time tracking (current video + last capture time).
    private var lastYtTitle: String? = null
    private var lastYtChannel: String? = null
    private var lastYtTickAt = 0L
    // True while a full watch page is/was playing, so watch time keeps counting
    // when the video goes full-screen and its on-screen title disappears.
    private var ytActivePlayback = false
    private val ytHandler = Handler(Looper.getMainLooper())
    private val ytPump = object : Runnable {
        override fun run() {
            try {
                pumpYoutubeWatchTime()
            } catch (_: Throwable) {
                ytPreviewTracker.reset()
                lastFeedScanAt = 0L
                lastFeedPositionKey = null
                ytActivePlayback = false
                lastYtTickAt = 0L
            } finally {
                if (serviceConnected) ytHandler.postDelayed(this, YT_PUMP_MS)
            }
        }
    }
    // Continuous browser guard so blocked sites are caught near-instantly.
    private val browserGuard = object : Runnable {
        override fun run() {
            var browsing = false
            try {
                // The event path may have just run the same pass; one budget
                // for both keeps the walk at ~2.5/s instead of up to 5/s.
                val now = System.currentTimeMillis()
                browsing = if (now - lastBrowserGuard < BROWSER_GUARD_MS) {
                    ForegroundApp.isBrowserForeground()
                } else {
                    lastBrowserGuard = now
                    guardBrowserNow()
                }
            } catch (_: Throwable) {
            } finally {
                // Only poll fast while a browser is actually open; otherwise
                // this loop was reading the whole window list several times a
                // second all day for nothing.
                ytHandler.postDelayed(
                    this,
                    if (browsing) BROWSER_GUARD_MS else BROWSER_IDLE_MS,
                )
            }
        }
    }
    // Periodic browser OCR guard: screenshots the browser and reads the words
    // rendered on the page (text the accessibility tree doesn't expose), then
    // blocks the page on any unsafe word.
    private data class ImageRequest(
        val ticket: BrowserPageSession.Ticket,
        val bounds: Rect,
        val startedAt: Long,
    )
    private var imageRequest: ImageRequest? = null
    private var lastOcrTicket: BrowserPageSession.Ticket? = null
    private var lastImgShot = 0L
    // aHash of the last scanned browser frame; identical frames skip the OCR
    // pass so a static page costs almost no battery.
    private var lastFrameSig = 0L
    // Consecutive unchanged frames; the shot interval doubles per step.
    @Volatile private var staticFrames = 0
    private val imageGuard = object : Runnable {
        override fun run() {
            var browsing = false
            try {
                browsing = guardBrowserImageNow()
            } catch (_: Throwable) {
            } finally {
                // A page that hasn't changed and a browser that hasn't fired an
                // event since the last shot is scanned progressively less often.
                val delay = if (!browsing) BROWSER_IDLE_MS
                else minOf(IMAGE_GUARD_MS shl staticFrames, IMAGE_GUARD_MAX_MS)
                ytHandler.postDelayed(this, delay)
            }
        }
    }
    private val textRecognizer by lazy {
        TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        val type = event?.eventType ?: return
        val pkg = event.packageName?.toString() ?: return

        if (type == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED ||
            type == AccessibilityEvent.TYPE_WINDOWS_CHANGED ||
            (type == AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED &&
                isUrlBarId(event.source?.viewIdResourceName))
        ) {
            browserSession.invalidate()
            browserContentDirty = true
        }

        // Anti-tamper first: block deactivate-admin / uninstall of GuardNest.
        if (guardTamperScreens(pkg)) return

        // Then block reaching any app's "App info" / "Uninstall" screen (the
        // dangerous long-press options) — the child must ask the parent instead.
        if (guardAppManagementScreens(pkg, type)) return

        if (type == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            // The lock overlay is a focusable window, so raising it fires this
            // event under our own package. Recording that as the foreground app
            // made the enforcement poller read it as "the child left the app",
            // hide the overlay, and flash it straight back — the flicker the
            // child saw on every blocked app.
            if (pkg != packageName || !LockOverlay.isShowing()) ForegroundApp.set(pkg)
            // Pause / bedtime: block every app except emergency calls & home.
            if (guardScreenTimeLock(pkg)) return
            if (guardAppAccess(pkg)) return
        }

        // For a browser, read the address bar and record the visited site.
        // Browser events and polling share a budget to avoid duplicate tree scans.
        if (pkg != packageName && ForegroundApp.isBrowser(pkg)) {
            // Any browser event means the tree may differ from the last scan.
            browserContentDirty = true
            staticFrames = 0
            val now = System.currentTimeMillis()
            if (now - lastBrowserGuard >= BROWSER_GUARD_MS) {
                lastBrowserGuard = now
                if (guardIncognito()) return
                // Enforce first (URL across all windows + page-text keyword scan) so
                // a bad site is blocked on load, not only after a refresh.
                guardBrowserNow(captureYoutube = true)
            }
        }

        // For a messaging app (WhatsApp only), read the visible on-screen chat text.
        if (pkg != packageName && CHAT_SCRAPE.containsKey(pkg)) {
            val now = System.currentTimeMillis()
            // Scan faster during a scroll so the fading floating date pill is
            // read before it disappears; otherwise keep the calmer cadence.
            val throttle =
                if (type == AccessibilityEvent.TYPE_VIEW_SCROLLED) CHAT_SCROLL_THROTTLE_MS
                else CAPTURE_THROTTLE_MS
            if (now - lastChatCapture >= throttle) {
                lastChatCapture = now
                captureChatText(pkg)
            }
            // Note: OCR screenshot capture is intentionally NOT used for chats —
            // it can't tell a message's side or time, which mangled the display.
        }

        // In the YouTube app (official, Vanced or ReVanced), record the video
        // the child is watching. Scrolling the feed fires events far faster than
        // the title can change, so the tree scan is coalesced.
        if (Pkgs.isYoutube(pkg)) {
            val now = System.currentTimeMillis()
            if (now - lastYtCapture >= CAPTURE_THROTTLE_MS) {
                lastYtCapture = now
                captureYoutube(pkg)
            }
        }
    }

    // Poll only previews; watch-page and Shorts capture keep their event paths.
    @Suppress("DEPRECATION")
    private fun captureYoutube(pkg: String, previewOnly: Boolean = false) {
        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
        val keyguard = getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        if (!serviceConnected || !Pkgs.isYoutube(pkg) || ForegroundApp.packageName != pkg ||
            pm?.isInteractive != true || keyguard?.isKeyguardLocked == true
        ) {
            ytPreviewTracker.reset()
            lastFeedScanAt = 0L
            lastFeedPositionKey = null
            ytActivePlayback = false
            lastYtTitle = null
            lastYtChannel = null
            lastYtTickAt = 0L
            return
        }
        val root = try {
            rootInActiveWindow
        } catch (_: Exception) {
            null
        }
        if (root == null) {
            ytPreviewTracker.reset()
            lastFeedScanAt = 0L
            lastFeedPositionKey = null
            ytActivePlayback = false
            lastYtTickAt = 0L
            return
        }
        try {
            if (!root.refresh() || root.packageName?.toString() != pkg || !root.isVisibleToUser) {
                ytPreviewTracker.reset()
                lastFeedScanAt = 0L
                lastFeedPositionKey = null
                ytActivePlayback = false
                lastYtTickAt = 0L
                return
            }
            if (!previewOnly) captureYoutubeSearch(pkg, root)
            val mediaActive = YoutubeWatch.mediaActive()
            if (!previewOnly && !mediaActive) {
                if (captureYoutubeShorts(pkg, root) || captureYoutubeWatchPage(pkg, root)) {
                    ytPreviewTracker.reset()
                    lastFeedScanAt = 0L
                    lastFeedPositionKey = null
                    return
                }
            } else {
                fun hasVisibleId(id: String): Boolean {
                    val matches = root.findAccessibilityNodeInfosByViewId("$pkg:id/$id")
                        ?: return false
                    return try {
                        matches.any { it.isVisibleToUser }
                    } finally {
                        matches.forEach { it.recycle() }
                    }
                }
                val shorts = REEL_IDS.any { hasVisibleId(it) }
                if (shorts || hasVisibleId("video_metadata_layout")) {
                    ytPreviewTracker.reset()
                    lastFeedScanAt = 0L
                    lastFeedPositionKey = null
                    if (mediaActive || shorts) {
                        ytActivePlayback = false
                        lastYtTickAt = 0L
                    }
                    return
                }
            }
            // Feed ownership is checked against its own title, not any session.
            captureYoutubeFeed(root)
        } catch (_: Exception) {
            ytPreviewTracker.reset()
            lastFeedScanAt = 0L
            lastFeedPositionKey = null
            ytActivePlayback = false
            lastYtTickAt = 0L
        } finally {
            root.recycle()
        }
    }

    // The last search seen in the YouTube app, so an open results page that
    // keeps firing events doesn't repeat the same record.
    private var lastYtSearch = ""

    /**
     * Records a search the child *submitted* in the YouTube app. The search box
     * is focused while typing; once submitted, the results screen shows the same
     * view holding the query without focus — that's the state recorded, so
     * keystrokes and suggestions never appear.
     *
     * Every window is searched, not just the active one: on some builds the
     * search bar and the results list are separate windows. The id also moved
     * between YouTube versions and forks rename the package, so each known id is
     * tried under the app's own namespace.
     */
    private fun captureYoutubeSearch(pkg: String, root: AccessibilityNodeInfo) {
        try {
            val roots = ArrayList<AccessibilityNodeInfo>()
            roots.add(root)
            try {
                windows?.forEach { w ->
                    val r = w.root ?: return@forEach
                    if (r.packageName?.toString() == pkg) roots.add(r)
                }
            } catch (_: Exception) {
            }
            for (r in roots) {
                for (id in YT_SEARCH_IDS) {
                    val box = r.findAccessibilityNodeInfosByViewId("$pkg:id/$id")
                        ?.firstOrNull { !it.text.isNullOrBlank() } ?: continue
                    if (box.isFocused) return // still typing
                    val query = box.text?.toString()?.trim() ?: continue
                    if (query.isEmpty() || query == lastYtSearch) return
                    // The box shows its hint on the empty search screen.
                    if (query.equals("search", true)) return
                    lastYtSearch = query
                    WebHistoryStore.recordSearchQuery(query, "YouTube")
                    return
                }
            }
        } catch (_: Exception) {
        }
    }

    /** Standard watch page: reads the video metadata block. Returns true if found. */
    private fun captureYoutubeWatchPage(pkg: String, root: AccessibilityNodeInfo): Boolean {
        return try {
            val meta = root
                .findAccessibilityNodeInfosByViewId("$pkg:id/video_metadata_layout")
                ?.firstOrNull() ?: return false
            val texts = ArrayList<String>()
            collectTexts(meta, texts, 0)
            val title = texts.firstOrNull {
                it.length >= 2 && it.lowercase() !in YT_NOISE
            } ?: return false
            val channel = texts.firstOrNull { it.startsWith("@") }
                ?: texts.getOrNull(texts.indexOf(title) + 1)
                    ?.takeIf { !it.contains("views", true) && it.lowercase() !in YT_NOISE }
                ?: ""
            recordYt(title, channel)
            ytActivePlayback = true
            true
        } catch (_: Exception) {
            false
        }
    }

    // Feed time has its own evidence-based accounting, never a dwell seed.
    private val ytPreviewTracker = YoutubePreviewTracker()
    private var lastFeedScanAt = 0L
    private var lastFeedWindowId = -1
    private var lastFeedForegroundAt = 0L
    private var lastFeedPositionKey: String? = null
    // Same idea for Shorts, which are scrolled through quickly.
    private var lastShortTitle: String? = null
    private var lastShortSince = 0L

    // Playback evidence must belong to one bounded, visible video card.
    @Suppress("DEPRECATION")
    private fun captureYoutubeFeed(root: AccessibilityNodeInfo) {
        val now = SystemClock.elapsedRealtime()
        if (lastFeedWindowId != root.windowId || lastFeedForegroundAt != ForegroundApp.changedAt) {
            ytPreviewTracker.reset()
            lastFeedScanAt = 0L
            lastFeedPositionKey = null
            lastFeedWindowId = root.windowId
            lastFeedForegroundAt = ForegroundApp.changedAt
        }
        if (lastFeedScanAt > 0L && now - lastFeedScanAt in 0L until YT_PUMP_MS) return
        lastFeedScanAt = now

        data class FeedNode(
            val node: AccessibilityNodeInfo,
            val parent: Int,
            val depth: Int,
            var complete: Boolean = true,
        )
        data class Preview(
            val cardIndex: Int,
            val titleIndex: Int,
            val bounds: Rect,
            val title: String,
            val channel: String,
            val evidence: YoutubePreviewTracker.Evidence,
            val position: Double?,
            val positionKey: String?,
        )

        val dm = resources.displayMetrics
        val viewport = Rect(0, 0, dm.widthPixels, dm.heightPixels)
        val rootBounds = Rect().also { root.getBoundsInScreen(it) }
        if (!viewport.intersect(rootBounds)) {
            ytPreviewTracker.reset()
            lastFeedPositionKey = null
            return
        }
        val minWidth = (dm.widthPixels * 0.55).toInt()
        val nodes = arrayListOf(FeedNode(root, -1, 0))
        val miniIds = listOf(
            "mini_player", "miniplayer", "minimized_player", "floating_player", "picture_in_picture",
        )
        val listClasses = listOf("RecyclerView", "ListView", "ScrollView")
        val pauseIds = setOf("pause_button", "preview_pause_button", "pause")
        val playIds = setOf("play_button", "preview_play_button", "play")
        val controlIds = pauseIds + playIds + setOf(
            "play_pause_button", "player_control_play_pause_replay_button",
        )
        val seekIds = setOf(
            "seek_bar", "seekbar", "time_bar", "player_seekbar",
            "player_progress_bar", "preview_progress", "playback_progress",
        )
        val clockIds = setOf("player_current_time", "current_time", "elapsed_time")
        val pauseLabels = setOf("pause", "pause video", "pause playback", "pause preview")
        val playLabels = setOf("play", "play video", "play preview", "resume", "resume video", "replay")
        fun idOf(node: AccessibilityNodeInfo) =
            node.viewIdResourceName.orEmpty().substringAfterLast('/').lowercase(Locale.ROOT)
        fun isMiniPlayer(node: AccessibilityNodeInfo): Boolean {
            val id = idOf(node)
            return miniIds.any { id.contains(it) }
        }
        fun isList(node: AccessibilityNodeInfo): Boolean {
            val cls = node.className?.toString().orEmpty()
            return node.isScrollable || node.collectionInfo != null ||
                listClasses.any { cls.contains(it) }
        }
        fun inside(index: Int, ancestor: Int): Boolean {
            var cursor = index
            while (cursor >= 0) {
                if (cursor == ancestor) return true
                cursor = nodes[cursor].parent
            }
            return false
        }
        fun clockPosition(text: String): Double? {
            val parts = text.trim().split(':')
            if (parts.size !in 2..3) return null
            val values = parts.map { it.toIntOrNull() ?: return null }
            if (values.any { it < 0 } || values.drop(1).any { it > 59 }) return null
            return values.fold(0.0) { total, value -> total * 60 + value }
        }

        try {
            var cursor = 0
            while (cursor < nodes.size) {
                val index = cursor++
                val entry = nodes[index]
                val node = entry.node
                val cd = node.contentDescription?.toString().orEmpty()
                if (isMiniPlayer(node) ||
                    (cd.length in 8..220 && looksLikeVideoDesc(cd) && !node.refresh())
                ) {
                    entry.complete = false
                    continue
                }
                val count = node.childCount
                if (entry.depth >= 24 || count > 40) entry.complete = false
                if (entry.depth >= 24) continue
                for (i in 0 until minOf(count, 40)) {
                    if (nodes.size >= 700) {
                        entry.complete = false
                        break
                    }
                    val child = node.getChild(i)
                    if (child == null) entry.complete = false
                    else nodes.add(FeedNode(child, index, entry.depth + 1))
                }
            }
            for (i in nodes.lastIndex downTo 1) {
                if (!nodes[i].complete) nodes[nodes[i].parent].complete = false
            }

            val descriptions = linkedMapOf<Int, Pair<String, String>>()
            for ((index, entry) in nodes.withIndex()) {
                val node = entry.node
                if (!node.isVisibleToUser || isMiniPlayer(node) || isList(node)) continue
                val cd = node.contentDescription?.toString()?.trim() ?: continue
                if (cd.length !in 8..220 || !looksLikeVideoDesc(cd)) continue
                val (title, channel) = parseFeedDescription(cd)
                if (title == cd || title.length < 3 || title.lowercase(Locale.ROOT) in YT_NOISE ||
                    YT_COUNT.matches(title) || title.all { it.isDigit() || it in ":., " }
                ) continue
                descriptions[index] = title to channel
            }
            if (descriptions.isNotEmpty()) {
                ytActivePlayback = false
                lastYtTitle = null
                lastYtChannel = null
                lastYtTickAt = 0L
            }

            val cards = linkedMapOf<Int, Int>()
            for (index in descriptions.keys) {
                var card = index
                for (hop in 0..3) {
                    if (card <= 0 || cards.size >= 12) break
                    val entry = nodes[card]
                    val node = entry.node
                    if (isList(node) || isMiniPlayer(node)) break
                    val bounds = Rect().also { node.getBoundsInScreen(it) }
                    val visible = Rect(bounds)
                    val singleTitle = descriptions.filterKeys { inside(it, card) }
                        .values.distinct().size == 1
                    val containsList = nodes.indices.any {
                        it != card && inside(it, card) && isList(nodes[it].node)
                    }
                    if (entry.complete && node.isVisibleToUser && singleTitle && !containsList &&
                        bounds.width() >= minWidth && bounds.height() >= bounds.width() * 0.3 &&
                        bounds.height() <= minOf(viewport.height() * 0.8, bounds.width() * 1.3) &&
                        visible.intersect(viewport) &&
                        visible.height().toLong() * visible.width() >=
                        bounds.height().toLong() * bounds.width() * 0.6
                    ) cards[card] = index
                    card = entry.parent
                }
            }

            var best: Preview? = null
            var bestRank = -1
            var bestDistance = Int.MAX_VALUE
            for ((card, titleIndex) in cards) {
                val description = descriptions.getValue(titleIndex)
                val bounds = Rect().also { nodes[card].node.getBoundsInScreen(it) }
                var playing = false
                var paused = false
                var position: Double? = null
                var positionKey: String? = null
                var positionRank = 0
                for ((index, entry) in nodes.withIndex()) {
                    if (!inside(index, card)) continue
                    val node = entry.node
                    val id = idOf(node)
                    val cls = node.className?.toString().orEmpty()
                    val control = cls.endsWith("Button") || id in controlIds
                    val seek = !id.contains("volume") && !id.contains("buffer") &&
                        (cls.endsWith("SeekBar") || id in seekIds)
                    val clock = id in clockIds
                    if ((!control && !seek && !clock) || !node.refresh() || !node.isVisibleToUser) continue
                    val rect = Rect().also { node.getBoundsInScreen(it) }
                    if (rect.isEmpty || !bounds.contains(rect) || !Rect.intersects(viewport, rect)) continue
                    val labels = listOf(node.contentDescription, node.text)
                        .map { it?.toString()?.trim()?.lowercase(Locale.ROOT).orEmpty() }
                    if (control && node.isEnabled && node.isClickable) {
                        val unlabelled = labels.all { it.isEmpty() }
                        if (labels.any { it in pauseLabels } || (unlabelled && id in pauseIds)) playing = true
                        if (labels.any { it in playLabels } || (unlabelled && id in playIds)) paused = true
                    }
                    val range = if (seek) node.rangeInfo else null
                    if (range != null && range.min.isFinite() && range.max.isFinite() &&
                        range.current.isFinite() && range.max > range.min &&
                        range.current in range.min..range.max && positionRank < 2
                    ) {
                        position = (range.current - range.min).toDouble()
                        positionKey = "$id:$cls:${range.min}:${range.max}"
                        positionRank = 2
                    } else if (clock && positionRank < 1) {
                        val elapsed = clockPosition(node.text?.toString().orEmpty())
                            ?: clockPosition(node.contentDescription?.toString().orEmpty())
                        if (elapsed != null) {
                            position = elapsed
                            positionKey = "$id:clock"
                            positionRank = 1
                        }
                    }
                }
                val evidence = when {
                    paused -> YoutubePreviewTracker.Evidence.PAUSED
                    playing -> YoutubePreviewTracker.Evidence.PLAYING_CONTROL
                    position != null -> YoutubePreviewTracker.Evidence.PLAYHEAD
                    else -> YoutubePreviewTracker.Evidence.NONE
                }
                val rank = when (evidence) {
                    YoutubePreviewTracker.Evidence.PLAYING_CONTROL -> 2
                    YoutubePreviewTracker.Evidence.PLAYHEAD -> 1
                    else -> continue
                }
                val distance = kotlin.math.abs(bounds.centerY() - viewport.centerY())
                if (rank > bestRank || (rank == bestRank && distance < bestDistance)) {
                    best = Preview(
                        card, titleIndex, bounds, description.first, description.second,
                        evidence, position, positionKey,
                    )
                    bestRank = rank
                    bestDistance = distance
                }
            }
            val preview = best
            if (preview == null) {
                ytPreviewTracker.reset()
                lastFeedPositionKey = null
                return
            }
            val cardNode = nodes[preview.cardIndex].node
            val titleNode = nodes[preview.titleIndex].node
            if (!cardNode.refresh() || !titleNode.refresh() ||
                !cardNode.isVisibleToUser || !titleNode.isVisibleToUser ||
                Rect().also { cardNode.getBoundsInScreen(it) } != preview.bounds ||
                parseFeedDescription(titleNode.contentDescription?.toString().orEmpty()) !=
                (preview.title to preview.channel)
            ) {
                ytPreviewTracker.reset()
                lastFeedPositionKey = null
                return
            }
            if (lastFeedPositionKey != preview.positionKey) ytPreviewTracker.reset()
            lastFeedPositionKey = preview.positionKey
            val credit = ytPreviewTracker.observe(
                title = preview.title,
                channel = preview.channel,
                timestampMs = now,
                evidence = preview.evidence,
                position = preview.position,
                visible = true,
                mediaCovers = YoutubeWatch.covers(preview.title),
            ) ?: return
            YoutubeStore.record(title = credit.title, channel = credit.channel, addMs = credit.addMs)
            val unsafe = ContentFilter.matchWords(credit.title.lowercase())
            if (unsafe != null) {
                ytPreviewTracker.reset()
                blockVideo(credit.title, unsafe)
                return
            }
            ContentWatch.video(this, credit.title, credit.channel)
        } finally {
            for (i in 1 until nodes.size) nodes[i].node.recycle()
        }
    }

    /** Heuristic: a YouTube feed thumbnail's description mentions the channel /
     *  view / age, so it's a real video (not a shelf header or ad button). */
    private fun looksLikeVideoDesc(cd: String): Boolean {
        val l = cd.lowercase()
        return l.contains(" by ") ||
            l.contains(" views") ||
            l.contains(" ago") ||
            YT_COUNT.containsMatchIn(cd)
    }

    /** Splits a feed thumbnail description into (title, channel), best effort.
     *  Format is usually "Title - Channel - duration - N views - N ago". */
    private fun parseFeedDescription(cd: String): Pair<String, String> {
        val parts = cd.split(" - ", " by ").map { it.trim() }.filter { it.isNotEmpty() }
        val title = parts.firstOrNull() ?: cd
        val channel = parts.getOrNull(1)
            ?.takeIf { !it.contains("view", true) && !it.contains("ago", true) }
            ?: ""
        return title to channel
    }

    /**
     * Captures a YouTube **Short** (watched by scrolling). Shorts have no
     * watch-page metadata; instead the reel overlay shows the channel "@handle"
     * and the caption. Returns true if a Short was detected and recorded.
     */
    private fun captureYoutubeShorts(pkg: String, root: AccessibilityNodeInfo): Boolean {
        val reel = REEL_IDS.firstNotNullOfOrNull { id ->
            root.findAccessibilityNodeInfosByViewId("$pkg:id/$id")?.firstOrNull()
        } ?: return false
        val texts = ArrayList<String>()
        collectTexts(reel, texts, 0)
        if (texts.isEmpty()) return false
        val channel = texts.firstOrNull { it.startsWith("@") } ?: ""
        // The caption/title: first substantial line that isn't the handle, a
        // like/view/comment count, or a bare number/duration.
        val caption = texts.firstOrNull {
            it.length >= 2 &&
                !it.startsWith("@") &&
                it.lowercase() !in YT_NOISE &&
                !YT_COUNT.containsMatchIn(it) &&
                !it.all { c -> c.isDigit() || c == ':' || c == '.' }
        }
        // A Short with no readable caption can't be told apart from any other
        // Short by the same channel. Recording it as "Short from @handle" made
        // every one of them merge into a single row with their watch time
        // summed, so an unidentifiable Short is skipped instead.
        val title = caption ?: return false
        // Shorts are watched by scrolling, so only count one the child actually
        // stayed on.
        val now = System.currentTimeMillis()
        if (title != lastShortTitle) {
            lastShortTitle = title
            lastShortSince = now
            return true
        }
        if (now - lastShortSince < SHORT_DWELL_MS) return true
        ytActivePlayback = false
        recordYt(title, channel, seedMs = SHORT_DWELL_MS)
        return true
    }

    /** Accumulates watch time for the current YouTube title and records it.
     *
     * [seedMs] is credited when this title is first seen, for the sources that
     * only recognise a video after it has already been on screen for a while.
     * Without it their watch time started at zero and never reached
     * `YoutubeStore.MIN_WATCHED_MS`, so the video never reached the parent. */
    private fun recordYt(title: String, channel: String, seedMs: Long = 0L) {
        val now = System.currentTimeMillis()
        // Add the gap since the last capture of the SAME video (ignoring big
        // gaps that mean the child was away/paused).
        val addMs = if (title == lastYtTitle) {
            val d = now - lastYtTickAt
            if (d in 1..YT_MAX_GAP_MS) d else 0L
        } else seedMs
        lastYtTitle = title
        if (channel.isNotBlank()) lastYtChannel = channel
        lastYtTickAt = now
        YoutubeStore.record(title, channel, addMs)
        // This is the on-screen path, so the child is actually looking at the
        // video and can be taken off it. The media-session path in the
        // notification listener only alerts: it also fires with the screen off
        // or the app in the background, where bouncing would interrupt nothing
        // the child is watching.
        val unsafe = ContentFilter.matchWords(title.lowercase())
        if (unsafe != null) {
            blockVideo(title, unsafe)
            return
        }
        ContentWatch.video(this, title, channel)
    }

    /** Leaves an unsafe video and says why, the same way a blocked page does. */
    /** Reports a search whose wording matches a blocked keyword.
     *
     * Word-boundary matching, like chat and video: a query is a short string,
     * and a substring hit ("ass" inside "class") would accuse a child of
     * searching for something they never typed. Alert only — the results page
     * itself is still judged by the URL and page-text guards.
     */
    private fun checkSearch(query: String, engine: String) {
        val hit = ContentFilter.matchWords(query.lowercase()) ?: return
        AlertLog.log(
            this, "unsafeSearch",
            "Searched \u201C$query\u201D on $engine (matched \u201C$hit\u201D)",
            throttleKey = "search:${query.lowercase()}",
            category = ContentFilter.categoryOf(hit) ?: WebFilter.REASON_CONTENT,
        )
    }

    /** Leaves an unsafe video and says why, the same way a blocked page does. */
    private fun blockVideo(title: String, matched: String) {
        val category = ContentFilter.categoryOf(matched) ?: WebFilter.REASON_CONTENT
        showBlockPage(null, "Hare Krishna, this video may not be safe for you")
        AlertLog.log(
            this, "unsafeVideo",
            "Blocked video (\u201C$matched\u201D): $title",
            throttleKey = "video:$title",
            category = category,
        )
    }

    // Preview polls run before media deferral and do not need accessibility events.
    private fun pumpYoutubeWatchTime() {
        captureYoutube(ForegroundApp.packageName, previewOnly = true)
        if (YoutubeWatch.mediaActive()) {
            ytActivePlayback = false
            lastYtTickAt = 0L
            return
        }
        if (!ytActivePlayback) return
        val title = lastYtTitle ?: return
        recordYt(title, lastYtChannel ?: "")
    }

    /** Depth-first collects up to a few visible text lines from a node subtree. */
    private fun collectTexts(node: AccessibilityNodeInfo, out: MutableList<String>, depth: Int) {
        if (depth > 10 || out.size > 18) return
        val t = node.text?.toString()?.trim()
        if (!t.isNullOrBlank()) out.add(t)
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            collectTexts(child, out, depth + 1)
        }
    }

    /**
     * While the device is linked and GuardNest is an active device admin, detect
     * the Settings screen that would deactivate our admin or uninstall the app,
     * and bounce the child out. (Android already blocks uninstalling an active
     * device-admin app, so blocking the deactivate screen protects both.)
     *
     * Returns true if it acted (so the event is consumed).
     */
    private var lastTamperScan = 0L

    private fun guardTamperScreens(pkg: String): Boolean {
        // Cheapest test first: this only ever fires on Settings/installer
        // screens, and it runs for every event from every app. isAdminActive()
        // is a binder call, so it must not come before this.
        val isSensitive = pkg in SENSITIVE_PACKAGES ||
            pkg.contains("settings") || pkg.contains("packageinstaller")
        if (!isSensitive) return false
        if (!ChildStore.isPaired(this)) return false
        if (!DeviceLockdown.isAdminActive(this)) return false
        // Scrolling a Settings page fires a stream of content-changed events;
        // walking the whole tree for each of them was the single most expensive
        // thing we did per event. A short throttle keeps detection effectively
        // instant while cutting the repeat scans.
        val now = System.currentTimeMillis()
        if (now - lastTamperScan < SCAN_THROTTLE_MS) return false
        lastTamperScan = now

        val root = try {
            rootInActiveWindow
        } catch (_: Exception) {
            null
        } ?: return false

        val text = collectText(root, StringBuilder(), 0).toString().lowercase()
        // Only act when this screen is clearly about GuardNest AND offers a
        // deactivate / uninstall / disable action.
        val mentionsUs = text.contains("maryada")
        val dangerous = DANGER_KEYWORDS.any { text.contains(it) }
        if (mentionsUs && dangerous) {
            // Self-heal: confirm the device is still linked. If the parent has
            // removed it, release device admin so uninstall is allowed instead
            // of blocking it.
            verifyStillLinked()
            performGlobalAction(GLOBAL_ACTION_BACK)
            AlertLog.log(
                this, "tamper",
                "Tried to remove or disable protection",
                throttleKey = "tamper:attempt",
            )
            val now = System.currentTimeMillis()
            if (now - lastTamperToast > 1500) {
                lastTamperToast = now
                Toast.makeText(
                    this,
                    "Ask your parent to remove this device before changing this.",
                    Toast.LENGTH_LONG
                ).show()
            }
            return true
        }
        return false
    }

    /**
     * Confirms with the server that this device is still in the family. If it
     * was removed, the local pairing is cleared and device admin released so the
     * child can uninstall the app (throttled to avoid excessive reads).
     */
    private fun verifyStillLinked() {
        val now = System.currentTimeMillis()
        if (now - lastPairingVerify < 4000) return
        lastPairingVerify = now
        val fid = ChildStore.familyId(this) ?: return
        val cid = ChildStore.childId(this) ?: return
        FirebaseFirestore.getInstance()
            .collection("families").document(fid)
            .collection("children").document(cid)
            .get()
            .addOnSuccessListener { doc ->
                // Only unlock on a definitive server answer. A cached miss (the
                // device is offline) must NOT release protection, or a child
                // could turn off the network and uninstall the app.
                if (!doc.exists() && !doc.metadata.isFromCache) {
                    DeviceLockdown.releaseForRemoval(this)
                    ChildStore.clear(this)
                    WebFilterVpnService.stop(this)
                }
            }
            .addOnFailureListener { e ->
                // Fail closed: protection stays on and the attempt is recorded.
                Diag.warn(this, "verifyStillLinked", e)
            }
    }

    private fun collectText(
        node: AccessibilityNodeInfo?,
        out: StringBuilder,
        depth: Int,
    ): StringBuilder {
        if (node == null || depth > 40 || out.length > 4000) return out
        node.text?.let { out.append(it).append(' ') }
        node.contentDescription?.let { out.append(it).append(' ') }
        for (i in 0 until node.childCount) {
            collectText(node.getChild(i), out, depth + 1)
        }
        return out
    }

    private var lastContactToast = 0L
    private var lastAppMgmtScan = 0L

    /**
     * Blocks the child from reaching Maryada's own "App info" / "Uninstall"
     * screen — including the launcher's long-press menu, which the tamper guard
     * never sees because it only watches Settings and the package installer.
     * Every other app can be managed normally.
     *
     * Returns true if it acted (the event is consumed).
     */
    private fun guardAppManagementScreens(pkg: String, type: Int): Boolean {
        val isUninstaller = pkg.contains("packageinstaller")
        val isSettings = pkg.contains("settings")
        val isLauncher = Pkgs.isLauncher(pkg)
        if (!isUninstaller && !isSettings && !isLauncher) return false
        if (!ChildStore.isPaired(this)) return false
        // For the launcher, only inspect when a new window/popup appears (the
        // long-press menu), not on every home-screen content change.
        if (isLauncher && type != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            return false
        }
        // Same throttle as the tamper scan: this also walks the whole tree.
        val scanAt = System.currentTimeMillis()
        if (scanAt - lastAppMgmtScan < SCAN_THROTTLE_MS) return false
        lastAppMgmtScan = scanAt

        val root = try {
            rootInActiveWindow
        } catch (_: Exception) {
            null
        } ?: return false
        val text = collectText(root, StringBuilder(), 0).toString().lowercase()

        // The uninstall confirmation clearly says "uninstall"; the Settings
        // app-info page and the launcher long-press menu show a cluster of app
        // actions (app info / uninstall / force stop / …). Require two markers
        // to avoid catching unrelated Settings or home screens.
        val isAppManagement = if (isUninstaller) {
            text.contains("uninstall")
        } else {
            APP_INFO_MARKERS.count { text.contains(it) } >= 2
        }
        if (!isAppManagement) return false
        // Only Maryada's own management screen is off-limits. Blocking every
        // app's meant the child (and the parent holding the phone) could not
        // uninstall anything at all, which was never the intent.
        if (!text.contains("maryada")) return false

        performGlobalAction(GLOBAL_ACTION_BACK)
        val now = System.currentTimeMillis()
        if (now - lastContactToast > 2000) {
            lastContactToast = now
            Toast.makeText(
                this,
                "Ask your parent to remove Maryada.",
                Toast.LENGTH_LONG
            ).show()
        }
        return true
    }

    /**
     * Pause / bedtime: the home screen stays usable, but the moment the child
     * opens any app the lock screen covers it (showing the schedule). Doesn't
     * bounce or freeze the phone — the child can go back to the home screen.
     * Returns true if it acted (the lock screen is covering an app).
     */
    private fun guardScreenTimeLock(pkg: String): Boolean {
        if (ScreenGuard.updateRequired) {
            // Transient system windows must not toggle the overlay (flicker).
            if (pkg == "android" || pkg.contains("systemui")) return false
            if (Pkgs.allowedDuringUpdate(pkg, packageName)) {
                LockOverlay.hide(this)
                return false
            }
            LockOverlay.show(this, ScreenGuard.UPDATE_TITLE, ScreenGuard.UPDATE_MESSAGE, update = true)
            return true
        }
        if (!ScreenGuard.locked) return false
        // Home screen → the device stays accessible, so drop the lock screen.
        if (Pkgs.isLauncher(pkg)) {
            LockOverlay.hide(this)
            return false
        }
        // Our own windows (the overlay / the Maryada app) and transient system
        // windows (status bar, system dialogs) must NOT toggle the overlay —
        // hiding/showing on those made it flicker on some apps. Leave it as-is.
        if (pkg == packageName || pkg == "android" || pkg.contains("systemui")) {
            return false
        }
        // A real app is open → cover it with the lock screen.
        LockOverlay.show(this, ScreenGuard.lockTitle, ScreenGuard.lockSubtitle)
        return true
    }

    /**
     * Covers an app the parent blocked with the same block screen the browser
     * shows for a blocked site. Bouncing the child to the home screen is only
     * the fallback for when the overlay permission has been revoked.
     */
    private fun guardAppAccess(pkg: String): Boolean {
        if (!ChildStore.isPaired(this)) return false
        val reason = AppAccessPolicy.reason(
            pkg, packageName, BlockedApps.packages, Permissions.appMonitoringState(this), ScreenGuard.overLimitApps,
        ) ?: return false
        if (LockOverlay.canShow(this)) {
            LockOverlay.show(
                this,
                reason.title,
                reason.message,
                AlertLog.appLabel(this, pkg),
            )
            return true
        }
        performGlobalAction(GLOBAL_ACTION_HOME)
        val now = System.currentTimeMillis()
        if (now - lastToast > 2000) {
            lastToast = now
            Toast.makeText(
                this, "${reason.title}. ${reason.message}", Toast.LENGTH_LONG
            ).show()
        }
        return true
    }

    private fun isAllowedDuringLockdown(pkg: String): Boolean {
        if (pkg == packageName) return true
        return Pkgs.isEssentialSystem(pkg) ||
            pkg.contains("packageinstaller") ||
            pkg.contains("vpndialogs")
    }

    /** Reads visible chat messages from a messaging app's conversation view. */
    private fun captureChatText(pkg: String) {
        val ids = CHAT_SCRAPE[pkg] ?: return
        val root = try {
            rootInActiveWindow
        } catch (_: Exception) {
            null
        } ?: return
        try {
            val chatName = firstText(root, ids.titleId) ?: return
            // The header subtitle sometimes carries the phone number (unsaved
            // contacts / business chats); keep it only if it looks like one.
            val number = phoneLike(firstText(root, ids.subtitleId))
                ?: phoneLike(chatName) ?: ""
            // Collect date anchors and message rows together, each tagged with
            // its vertical screen position. WhatsApp's conversation is a
            // recycling, reverse-laid-out list, so the accessibility tree's own
            // order doesn't match the visual order — sorting by position is the
            // only reliable way to know which date a message sits under.
            val rows = ArrayList<ChatRow>()
            scanChatRows(root, ids, 0, rows, intArrayOf(6000))
            // Visual top-to-bottom. A stable sort keeps the floating date pill
            // (which overlaps the top message) ahead of that message.
            rows.sortBy { it.top }
            // Each message inherits the nearest date anchor above it: the pill
            // dates the top of the window (where the inline separator has already
            // scrolled off), and inline separators date everything below them.
            var currentDay = 0L
            // How many times each text has already been seen in this pass — the
            // only trustworthy way to tell a genuinely repeated message from
            // the same message being read again.
            val seen = HashMap<String, Int>()
            for (row in rows) {
                val node = row.node
                if (node == null) {
                    if (row.day > 0L) currentDay = row.day
                    continue
                }
                val text = node.text?.toString()?.trim()
                if (text.isNullOrBlank()) continue
                // Isolate this one message's row so the time and the send/read
                // ticks can't be confused with a neighbouring message.
                val bubble = tightBubble(node, ids.messageId)
                val timeLabel = bubbleTime(bubble, ids.dateId)
                // WhatsApp right-aligns the child's own messages; the delivery
                // ticks only back that up when they're present.
                val outgoing = bubbleSide(bubble, node, ids.statusId)
                val occurrence = seen[text] ?: 0
                seen[text] = occurrence + 1
                MessageStore.record(
                    appLabel(pkg), chatName, text, outgoing, timeLabel, number,
                    currentDay, occurrence,
                )
                ContentWatch.message(
                    this, appLabel(pkg), chatName, text, outgoing == true,
                )
            }
        } catch (e: Exception) {
            Diag.warn(this, "captureChatText", e)
        }
    }

    /**
     * The clock label WhatsApp prints in the corner of the bubble ("10:24 pm").
     *
     * Only text that actually looks like a time is accepted: the date view also
     * carries things like "Yesterday" or a sender name on some builds, and
     * taking the first non-blank line stamped those onto the message. Builds
     * that don't expose the id at all are handled by scanning the bubble for the
     * same short line.
     */
    private fun bubbleTime(bubble: AccessibilityNodeInfo?, dateId: String): String {
        if (bubble == null) return ""
        bubble.findAccessibilityNodeInfosByViewId(dateId)
            ?.mapNotNull { it.text?.toString()?.trim() }
            ?.firstOrNull { CLOCK_RE.matches(it) }
            ?.let { return it }
        val texts = ArrayList<String>()
        collectTexts(bubble, texts, 0)
        return texts.firstOrNull { CLOCK_RE.matches(it) } ?: ""
    }

    /** A scanned conversation row: either a message ([node] set, [day] 0) or a
     *  date anchor ([node] null, [day] the resolved day). [top] is its vertical
     *  screen position, used to order rows the way they actually appear. */
    private class ChatRow(val top: Int, val node: AccessibilityNodeInfo?, val day: Long)

    /**
     * Depth-first walk collecting message rows and date anchors. Anchors are the
     * inline day separators *and* WhatsApp's floating scroll-date pill — the pill
     * isn't the separator's view id and its id varies by build, so it's matched
     * by its content (a bare date label) rather than by id.
     */
    private fun scanChatRows(
        node: AccessibilityNodeInfo?,
        ids: ChatIds,
        depth: Int,
        out: MutableList<ChatRow>,
        budget: IntArray,
    ) {
        // WhatsApp nests a conversation row ~25-60 levels deep, so a shallow
        // depth cap silently found no rows at all. The node budget is what
        // actually bounds the walk.
        if (node == null || depth > CHAT_SCAN_MAX_DEPTH || out.size > 240) return
        if (--budget[0] < 0) return
        when (node.viewIdResourceName) {
            ids.dividerId -> {
                val day = dividerText(node)?.let { resolveDay(it) } ?: 0L
                out.add(ChatRow(topOf(node), null, day))
                return
            }

            ids.messageId -> {
                out.add(ChatRow(topOf(node), node, 0L))
                return
            }
        }
        // The floating scroll-date pill (and any other standalone date label): a
        // leaf whose entire text is a date. resolveDay returns 0 for a bubble
        // time like "10:24 PM", so per-message times are never mistaken for it,
        // and a message that merely reads "Monday" is caught by the messageId
        // branch above before it can reach here.
        if (node.childCount == 0) {
            val t = node.text?.toString()?.trim()
            if (!t.isNullOrEmpty() && t.length <= 24) {
                val day = resolveDay(t)
                if (day > 0L) {
                    out.add(ChatRow(topOf(node), null, day))
                    return
                }
            }
        }
        for (i in 0 until node.childCount) {
            scanChatRows(node.getChild(i), ids, depth + 1, out, budget)
        }
    }

    /** Screen-space top of [node], for ordering rows the way they appear. */
    private fun topOf(node: AccessibilityNodeInfo): Int {
        val r = Rect()
        node.getBoundsInScreen(r)
        return r.top
    }

    /** The divider's date text — on the node itself or a text child under it. */
    private fun dividerText(node: AccessibilityNodeInfo, depth: Int = 0): String? {
        node.text?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
        if (depth >= 4) return null
        for (i in 0 until node.childCount) {
            val c = node.getChild(i) ?: continue
            dividerText(c, depth + 1)?.let { return it }
        }
        return null
    }

    /**
     * Turns a separator label into the start of that day in millis, or 0 when it
     * can't be read. Resolved at capture time so the stored value stays put:
     * "Today" becomes "Yesterday" tomorrow, and keying anything off the label
     * itself would make the same message look new.
     */
    private fun resolveDay(label: String): Long {
        val l = label.trim().lowercase(Locale.ROOT)
        val cal = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }
        if (l == "today") return cal.timeInMillis
        if (l == "yesterday") {
            cal.add(Calendar.DAY_OF_YEAR, -1)
            return cal.timeInMillis
        }
        // WhatsApp shows a weekday name for the past week; that means the most
        // recent one before today.
        val weekday = WEEKDAYS.indexOf(l)
        if (weekday >= 0) {
            // WEEKDAYS is Monday-first (0..6); Calendar is Sunday-first (1..7).
            // The old `weekday + Calendar.MONDAY` mapped Sunday to 8, which no
            // Calendar day ever equals, so every "Sunday" separator failed to
            // resolve and its messages lost their date.
            val target = ((weekday + 1) % 7) + 1
            var guard = 0
            do {
                cal.add(Calendar.DAY_OF_YEAR, -1)
                guard++
            } while (cal.get(Calendar.DAY_OF_WEEK) != target && guard < 8)
            return if (guard < 8) cal.timeInMillis else 0L
        }
        val m = Regex("^(\\d{1,2})[/.-](\\d{1,2})[/.-](\\d{2,4})$").find(l) ?: return 0L
        val day = m.groupValues[1].toIntOrNull() ?: return 0L
        val month = m.groupValues[2].toIntOrNull() ?: return 0L
        var year = m.groupValues[3].toIntOrNull() ?: return 0L
        if (year < 100) year += 2000
        return try {
            cal.set(year, month - 1, day, 0, 0, 0)
            cal.set(Calendar.MILLISECOND, 0)
            cal.timeInMillis
        } catch (_: Exception) {
            0L
        }
    }

    /**
     * Which side of the conversation this row sits on: true outgoing, false
     * incoming, null when the row gave nothing to go on.
     *
     * Delivery ticks come first because only the child's own messages have
     * them. Alignment is the fallback, compared as a *ratio* of the two side
     * gaps rather than a fixed margin: a long message nearly fills the width, so
     * an absolute margin read it as centred and the row lost its side. Nothing
     * is guessed — a row that reads as neither must stay unknown, because the
     * store uses the side to tell apart the same short text sent by both people.
     */
    private fun bubbleSide(
        bubble: AccessibilityNodeInfo?,
        textNode: AccessibilityNodeInfo,
        statusId: String,
    ): Boolean? {
        if (bubble != null) {
            if (bubble.findAccessibilityNodeInfosByViewId(statusId)
                    ?.isNotEmpty() == true
            ) {
                return true
            }
            if (hasStatusDescription(bubble, 0)) return true
        }
        sideOf(textNode)?.let { return it }
        return bubble?.let { sideOf(it) }
    }

    /**
     * True when [node] sits clearly to the right, false clearly to the left, and
     * null when the two gaps are too close to call.
     */
    private fun sideOf(node: AccessibilityNodeInfo): Boolean? {
        val screenWidth = resources.displayMetrics.widthPixels
        if (screenWidth <= 0) return null
        val bounds = Rect()
        node.getBoundsInScreen(bounds)
        if (bounds.width() <= 0) return null
        // +1 keeps the ratio finite when a bubble touches the screen edge.
        val leftGap = bounds.left + 1
        val rightGap = (screenWidth - bounds.right) + 1
        return when {
            leftGap > rightGap * SIDE_RATIO -> true
            rightGap > leftGap * SIDE_RATIO -> false
            else -> null
        }
    }

    /** Recursively checks a bubble for a delivery-status content-description. */
    private fun hasStatusDescription(node: AccessibilityNodeInfo, depth: Int): Boolean {
        if (depth > 6) return false
        val cd = node.contentDescription?.toString()?.lowercase(java.util.Locale.ROOT)
        if (cd != null && STATUS_WORDS.any { cd.contains(it) }) return true
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            if (hasStatusDescription(child, depth + 1)) return true
        }
        return false
    }

    /**
     * Returns the widest ancestor of [node] that still contains exactly one
     * message — i.e. this single message's row — so its date / status ticks
     * belong only to it. Returns null if none is found.
     */
    private fun tightBubble(
        node: AccessibilityNodeInfo,
        messageId: String,
    ): AccessibilityNodeInfo? {
        var cur: AccessibilityNodeInfo? = node.parent
        var best: AccessibilityNodeInfo? = null
        var depth = 0
        while (cur != null && depth < 4) {
            val msgs = cur.findAccessibilityNodeInfosByViewId(messageId)
            if (msgs != null && msgs.size > 1) break // ancestor spans >1 message
            best = cur
            cur = cur.parent
            depth++
        }
        return best
    }

    /** Returns the trimmed string if it looks like a phone number, else null. */
    private fun phoneLike(s: String?): String? {
        val t = s?.trim() ?: return null
        if (t.count { it.isDigit() } < 7) return null
        if (!Regex("^[+]?[0-9 ()\\-]{7,}$").matches(t)) return null
        return t
    }

    /**
     * Takes a screenshot of the current WhatsApp chat and OCRs it to text,
     * feeding any message-like lines into the store. This is a fallback for
     * content the node scrape misses (e.g. obfuscated views, image captions).
     *
     * Uses the accessibility screenshot API (no MediaProjection consent / cast
     * icon). Requires API 30+ and is heavily throttled.
     */
    private fun captureChatShot(pkg: String) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        val now = System.currentTimeMillis()
        if (shotInFlight || now - lastShot < SHOT_INTERVAL_MS) return
        val chatName = try {
            rootInActiveWindow?.let { firstText(it, CHAT_SCRAPE[pkg]!!.titleId) }
        } catch (_: Exception) {
            null
        } ?: return // only inside an open conversation
        lastShot = now
        shotInFlight = true
        try {
            takeScreenshot(
                Display.DEFAULT_DISPLAY,
                mainExecutor,
                object : TakeScreenshotCallback {
                    override fun onSuccess(screenshot: ScreenshotResult) {
                        onShot(screenshot, appLabel(pkg), chatName)
                    }

                    override fun onFailure(errorCode: Int) {
                        shotInFlight = false
                    }
                }
            )
        } catch (_: Exception) {
            shotInFlight = false
        }
    }

    /** Converts a screenshot to a software bitmap and runs OCR on it. */
    @RequiresApi(Build.VERSION_CODES.R)
    private fun onShot(screenshot: ScreenshotResult, app: String, chatName: String) {
        val buffer = screenshot.hardwareBuffer
        try {
            val hw = Bitmap.wrapHardwareBuffer(buffer, screenshot.colorSpace)
            if (hw == null) {
                shotInFlight = false
                return
            }
            // ML Kit needs a readable (software) bitmap.
            val bmp = hw.copy(Bitmap.Config.ARGB_8888, false)
            hw.recycle()
            if (bmp == null) {
                shotInFlight = false
                return
            }
            textRecognizer.process(InputImage.fromBitmap(bmp, 0))
                .addOnSuccessListener { result ->
                    for (block in result.textBlocks) {
                        for (line in block.lines) {
                            val text = line.text.trim()
                            if (isMessageLine(text)) {
                                MessageStore.record(app, chatName, text)
                                ContentWatch.message(
                                    this, app, chatName, text, false,
                                )
                            }
                        }
                    }
                    bmp.recycle()
                    shotInFlight = false
                }
                .addOnFailureListener {
                    bmp.recycle()
                    shotInFlight = false
                }
        } catch (_: Exception) {
            shotInFlight = false
        } finally {
            try {
                buffer.close()
            } catch (_: Exception) {
            }
        }
    }

    /** Filters out UI chrome / timestamps so only message-like text is kept. */
    private fun isMessageLine(text: String): Boolean {
        if (text.length < 2 || text.length > 400) return false
        // Drop bare timestamps like "10:24", "10:24 PM".
        if (Regex("^\\d{1,2}:\\d{2}(\\s?[AaPp][Mm])?$").matches(text)) return false
        // Must contain at least one letter or digit.
        if (!text.any { it.isLetterOrDigit() }) return false
        return true
    }

    private fun firstText(
        root: android.view.accessibility.AccessibilityNodeInfo,
        viewId: String,
    ): String? {
        return try {
            root.findAccessibilityNodeInfosByViewId(viewId)
                ?.firstOrNull { !it.text.isNullOrBlank() }
                ?.text?.toString()?.trim()
        } catch (_: Exception) {
            null
        }
    }

    private fun appLabel(pkg: String): String {
        return try {
            packageManager.getApplicationLabel(
                packageManager.getApplicationInfo(pkg, 0)
            ).toString()
        } catch (_: Exception) {
            pkg.substringAfterLast('.').replaceFirstChar { it.uppercase() }
        }
    }

    private var lastIncognitoAction = 0L

    /**
     * Best-effort incognito/private-browsing block for devices that aren't
     * Device Owner (on Device Owner, incognito is disabled outright via a
     * managed config, so this never triggers). Detects the incognito indicator
     * and bounces the child out. Returns true if it acted.
     */
    private fun guardIncognito(): Boolean {
        if (!ChildStore.isPaired(this)) return false
        val now = System.currentTimeMillis()
        if (now - lastIncognitoAction < 1500) return false
        // The site admin may permit private browsing. Device Owner would have
        // enforced that through a managed config, but that call no-ops on a
        // phone we do not own, so this guard is the only thing deciding.
        if (WebFilter.allowIncognito) return false
        val root = try {
            rootInActiveWindow
        } catch (_: Exception) {
            null
        } ?: return false
        if (!isIncognito(root)) return false
        lastIncognitoAction = now
        showBlockPage(
            null,
            "Hare Krishna, private browsing is turned off on this phone.",
            title = "Incognito Disabled",
        )
        return true
    }

    /**
     * Detects an incognito/private session from the browser UI: the toolbar's
     * "incognito" indicator (content description) or the private New-Tab page
     * text. Bounded scan; precise markers to avoid false positives from page
     * content.
     */
    private fun isIncognito(root: AccessibilityNodeInfo): Boolean {
        val queue = ArrayDeque<AccessibilityNodeInfo>()
        queue.add(root)
        var scanned = 0
        while (queue.isNotEmpty() && scanned < 300) {
            val node = queue.removeFirst()
            scanned++
            // The toolbar's incognito/private badge has a SHORT content
            // description ("Incognito"). Match it exactly so the "New incognito
            // tab" MENU ITEM (which merely offers it) doesn't count.
            val cd = node.contentDescription?.toString()?.trim()?.lowercase()
            if (cd != null && cd in INCOGNITO_BADGES) {
                return true
            }
            // The private/incognito New-Tab page shows a distinctive sentence
            // that never appears in a menu.
            val t = node.text?.toString()?.lowercase()
            if (t != null && PRIVATE_MARKERS.any { t.contains(it) }) {
                return true
            }
            for (i in 0 until node.childCount) {
                node.getChild(i)?.let { queue.add(it) }
            }
        }
        return false
    }

    /** Records a browser-tab YouTube video from the address already read by
     *  the guard pass, so the URL bar is not walked a second time. */
    private fun captureBrowserYoutube(addr: String) {
        val root = try {
            rootInActiveWindow
        } catch (_: Exception) {
            null
        } ?: return
        try {
            maybeCaptureBrowserYoutube(root, addr)
        } catch (_: Exception) {
        }
    }

    // Only native toolbar fields are addresses; document links are never a fallback.
    private fun readBrowserAddress(root: AccessibilityNodeInfo, pkg: String): String? {
        // Each findAccessibilityNodeInfosByViewId is a binder round-trip, and
        // this used to try all ten ids on every window of every read. Remember
        // the one that worked for this browser and try it first.
        val known = urlBarIdCache[pkg]
        if (known != null) {
            addressOfViewId(root, known, pkg)?.let { return it }
        }
        for (id in URL_BAR_IDS) {
            val viewId = if (id.contains(":")) id else "$pkg:id/$id"
            if (viewId == known) continue
            val text = addressOfViewId(root, viewId, pkg)
            if (text != null) {
                urlBarIdCache[pkg] = viewId
                return text
            }
        }
        return findToolbarAddress(root, pkg)
    }

    private fun addressOfViewId(root: AccessibilityNodeInfo, viewId: String, pkg: String): String? {
        val nodes = root.findAccessibilityNodeInfosByViewId(viewId)
        if (nodes.isNullOrEmpty()) return null
        for (node in nodes) {
            if (!BrowserNodePolicy.isAddressField(
                    pkg, node.packageName?.toString(), node.isVisibleToUser,
                    insideWebDocument(node), knownToolbarId = true, editable = node.isEditable,
                )
            ) continue
            val text = node.text?.toString()
            if (text != null && WebAddress.parse(text) != null) return text
        }
        return null
    }

    private fun readCurrentBrowserView(): BrowserView? {
        if (!serviceConnected || !ChildStore.isPaired(this) || ChildStore.tempAccess(this)) return null
        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
        val keyguard = getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        if (pm?.isInteractive == false || keyguard?.isKeyguardLocked == true) return null
        return try {
            val all = windows.orEmpty().sortedByDescending { it.layer }
            val active = rootInActiveWindow ?: return null
            val pkg = active.packageName?.toString() ?: return null
            if (!ForegroundApp.isBrowser(pkg)) return null
            if (pkg != WebFilter.DEFAULT_BROWSER) return null
            val browserRoots = all.filter { it.type == AccessibilityWindowInfo.TYPE_APPLICATION }
                .mapNotNull { window -> window.root?.takeIf { it.packageName?.toString() == pkg }?.let { window to it } }
            val roots = (listOf(active) + browserRoots.filter {
                it.first.isActive || it.first.isFocused || it.second.windowId == active.windowId
            }.map { it.second }).distinctBy { it.windowId }
            if (roots.any { isEditingAddressBar(it) }) return null
            var candidates = roots.mapNotNull { root ->
                readBrowserAddress(root, pkg)?.let { raw -> WebAddress.parse(raw)?.let { root to it } }
            }
            if (candidates.isEmpty()) {
                candidates = browserRoots.mapNotNull { (_, root) ->
                    if (isEditingAddressBar(root)) null else readBrowserAddress(root, pkg)?.let { raw ->
                        WebAddress.parse(raw)?.let { root to it }
                    }
                }
            }
            val focusedWindow = browserRoots.firstOrNull { it.first.isFocused }?.second?.windowId
            val (toolbarId, address) = BrowserNodePolicy.selectAddress(
                active.windowId, focusedWindow, candidates.map { it.first.windowId to it.second },
            ) ?: return null
            val toolbar = candidates.first { it.first.windowId == toolbarId }.first
            ForegroundApp.set(pkg)
            BrowserView(
                BrowserPage(pkg, active.windowId, address),
                listOf(active, toolbar).distinctBy { it.windowId },
            )
        } catch (_: Exception) {
            null
        }
    }

    private fun isEditingAddressBar(root: AccessibilityNodeInfo): Boolean {
        val focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT) ?: return false
        return focused.isEditable && !insideWebDocument(focused)
    }

    private fun isUrlBarId(id: String?): Boolean = id != null &&
        URL_BAR_IDS.any { it.substringAfterLast('/') == id.substringAfterLast('/') }

    private fun isWebDocument(node: AccessibilityNodeInfo): Boolean {
        val type = node.className?.toString().orEmpty()
        return type.contains("WebView") || type.contains("GeckoView")
    }

    private fun insideWebDocument(node: AccessibilityNodeInfo): Boolean {
        var current: AccessibilityNodeInfo? = node
        repeat(60) {
            val n = current ?: return false
            if (isWebDocument(n)) return true
            current = n.parent
        }
        return true
    }

    private fun currentPageMatches(ticket: BrowserPageSession.Ticket): Boolean =
        browserSession.isCurrent(ticket, readCurrentBrowserView()?.page)

    /** Returns true while a browser is foreground (so the caller polls fast). */
    private fun guardBrowserNow(captureYoutube: Boolean = false): Boolean {
        val view = readCurrentBrowserView()
        val ticket = browserSession.observe(view?.page)
        if (view == null || ticket == null) {
            WebHistoryStore.endVisit()
            return false
        }
        val addr = "https://${view.page.address.key}"
        WebHistoryStore.recordVisit(addr)
        WebHistoryStore.recordSearch(addr)
        // Light protection: only adult/gambling and the parent's block list.
        if (ProtectionMode.light) {
            enforceLightWebFilter(ticket)
            return true
        }
        if (enforceWebFilter(ticket)) return true
        if (captureYoutube) captureBrowserYoutube(addr)
        scanPageContent(view, ticket)
        return true
    }

    /**
     * When the child is watching YouTube in a *browser* (youtube.com) rather
     * than the app, records the video into the YouTube history. The video title
     * is taken from the browser tab/page title (e.g. "Video Title - YouTube").
     */
    private fun maybeCaptureBrowserYoutube(
        root: AccessibilityNodeInfo,
        addressText: String,
    ) {
        val h = hostOf(addressText) ?: return
        if (h != "youtube.com" && !h.endsWith(".youtube.com") && h != "youtu.be") {
            return
        }
        val raw = (activeWindowTitle() ?: browserPageTitle(root))?.trim() ?: return
        // YouTube page titles look like "Video Title - YouTube". Anything else
        // (home feed, a channel, search) usually isn't a single watched video.
        val lower = raw.lowercase()
        if (!lower.endsWith("- youtube") && !lower.endsWith("- youtube.com")) return
        var name = raw
        val dash = name.lastIndexOf('-')
        if (dash > 0) name = name.substring(0, dash)
        name = name.trim().trimEnd('-', ' ')
        // Drop the notification-count prefix Chrome adds, e.g. "(3) Title".
        name = name.replace(Regex("^\\(\\d+\\)\\s*"), "").trim()
        if (name.length < 2 || name.equals("youtube", ignoreCase = true)) return
        // recordYt (not a bare record) so repeated captures of the same title
        // accrue watch time — otherwise a browser-watched video could never
        // cross the minimum-watched threshold and would stay invisible.
        recordYt(name, "")
    }

    /** The active window's accessibility title (Chrome sets this to the page
     *  title). Null if unavailable. */
    private fun activeWindowTitle(): String? {
        return try {
            windows?.firstOrNull { it.isActive }?.title?.toString()
                ?: windows?.firstOrNull { it.isFocused }?.title?.toString()
        } catch (_: Exception) {
            null
        }
    }

    /** Falls back to the WebView node's title/description when the window title
     *  isn't available. */
    private fun browserPageTitle(root: AccessibilityNodeInfo): String? {
        val queue = ArrayDeque<AccessibilityNodeInfo>()
        queue.add(root)
        var steps = 0
        while (queue.isNotEmpty() && steps < 400) {
            steps++
            val n = queue.removeFirst()
            val cn = n.className?.toString() ?: ""
            if (cn.contains("WebView")) {
                val t = n.contentDescription?.toString() ?: n.text?.toString()
                if (!t.isNullOrBlank()) return t
            }
            for (i in 0 until n.childCount) {
                n.getChild(i)?.let { queue.add(it) }
            }
        }
        return null
    }

    private fun findToolbarAddress(root: AccessibilityNodeInfo, pkg: String): String? {
        if (insideWebDocument(root)) return null
        val queue = ArrayDeque<AccessibilityNodeInfo>()
        queue.add(root)
        var scanned = 0
        while (queue.isNotEmpty() && scanned < 400) {
            val node = queue.removeFirst()
            scanned++
            if (node.packageName?.toString() != pkg || !node.isVisibleToUser || isWebDocument(node)) continue
            val text = node.text?.toString()
            if (BrowserNodePolicy.isAddressField(
                    pkg, node.packageName?.toString(), node.isVisibleToUser,
                    insideDocument = false, knownToolbarId = false, editable = node.isEditable,
                ) && text != null && WebAddress.parse(text) != null
            ) {
                return text
            }
            for (i in 0 until node.childCount) {
                node.getChild(i)?.let { queue.add(it) }
            }
        }
        return null
    }

    /** Blocks the page (leaves the site) when the address-bar host is filtered
     *  by the parent's rule, contains a blocked brand keyword (e.g.
     *  parimatch.com, pornhub.com), or is YouTube (always blocked in the browser
     *  — the child should use the YouTube app instead). */
    private fun enforceLightWebFilter(ticket: BrowserPageSession.Ticket): Boolean {
        val host = ticket.page.address.host
        val reason = WebFilter.reasonFor(host) ?: return false
        if (reason != WebFilter.REASON_BLOCKLIST && reason !in ProtectionMode.LIGHT_CATEGORIES) return false
        if (!currentPageMatches(ticket)) return false
        val source = if (reason == WebFilter.REASON_BLOCKLIST) "Parent's block list" else "Category list: $reason"
        showBlockPage(host, "Hare Krishna, this website may not be safe for you", source = source)
        val category = if (reason == WebFilter.REASON_BLOCKLIST) WebFilter.categoryHint(host) ?: reason else reason
        WebHistoryStore.recordBlocked(host, category)
        AlertLog.log(
            this, "blockedWebsite",
            "Blocked $host ($source)",
            throttleKey = "site:$host",
            category = category,
        )
        return true
    }

    private fun enforceWebFilter(ticket: BrowserPageSession.Ticket): Boolean {
        val host = ticket.page.address.host
        if (ContentFilter.isAllowedDomain(host)) return false
        val youtubeWeb = WebFilter.isYoutubeWeb(host) && !WebFilter.policy().allowYoutubeWeb
        val vouched = ContentFilter.isAllowedDomain(host)
        val brandHit = if (vouched || !WebFilter.enabled) null else ContentFilter.matchHost(host)
        val filterReason = WebFilter.reasonFor(host)
        if (!youtubeWeb && filterReason == null && brandHit == null) {
            val network = currentNetworkKey()
            if (WebFilter.enabled && !vouched && !WebFilter.isSearchEngine(host) && network != null) {
                FamilyDnsCheck.check(host, network, { ytHandler.post(it) }) {
                    if (currentNetworkKey() == network) blockByFamilyDns(ticket)
                }
            }
            return false
        }
        val source = when {
            youtubeWeb -> "YouTube browser rule"
            filterReason == WebFilter.REASON_BLOCKLIST -> "Parent's block list"
            filterReason != null -> "Category list: $filterReason"
            else -> "Domain keyword rule"
        }
        if (!currentPageMatches(ticket)) return false
        showBlockPage(
            host,
            if (youtubeWeb) "YouTube works in the app, not the browser."
            else "Hare Krishna, this website may not be safe for you",
            source = source,
        )
        // Prefer a real category over "the parent listed it", so a gambling site
        // reads as Gambling however it was caught.
        val brandCategory = brandHit?.let { ContentFilter.categoryOf(it) }
        val category = when {
            youtubeWeb -> WebFilter.REASON_YOUTUBE
            filterReason != null &&
                filterReason != WebFilter.REASON_BLOCKLIST -> filterReason
            brandCategory != null -> brandCategory
            else -> WebFilter.categoryHint(host)
                ?: filterReason
                ?: WebFilter.REASON_KEYWORD
        }
        WebHistoryStore.recordBlocked(host, category)
        val reason = when {
            youtubeWeb -> "YouTube is only allowed in the app"
            filterReason != null -> source
            else -> "domain keyword: \u201C$brandHit\u201D"
        }
        AlertLog.log(
            this, "blockedWebsite",
            "Blocked $host ($reason)",
            throttleKey = "site:$host",
            category = category,
        )
        return true
    }

    private fun currentNetworkKey(): String? = try {
        (getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager)?.activeNetwork?.toString()
    } catch (_: Exception) { null }

    private fun blockByFamilyDns(ticket: BrowserPageSession.Ticket) {
        val host = ticket.page.address.host
        if (!WebFilter.enabled || ContentFilter.isAllowedDomain(host) || WebFilter.isSearchEngine(host) ||
            !currentPageMatches(ticket)
        ) return
        showBlockPage(host, "Hare Krishna, this website may not be safe for you", source = "Confirmed DNS filtering")
        WebHistoryStore.recordBlocked(host, WebFilter.REASON_CONTENT)
        AlertLog.log(
            this, "blockedWebsite",
            "Blocked $host (two DNS filters refused; unfiltered lookup succeeded)",
            throttleKey = "site:$host",
            category = WebFilter.REASON_CONTENT,
        )
    }

    /** Shows the block message as a brief floating notice, throttled so repeated
     *  scans of the same page don't spam it. Uses an overlay (not a system toast)
     *  so it shows even while GuardNest is backgrounded. */
    /**
     * Sends the browser back off the unsafe page and shows the full-screen
     * [BlockActivity] block page. Throttled so a burst of detections doesn't
     * relaunch it (the singleTask activity dedupes anyway). The bounce happens
     * while the browser is still foreground, so it's hidden behind the block
     * page and closing the page returns the child to the previous safe page.
     */
    private fun showBlockPage(
        host: String?,
        message: String,
        title: String = "",
        source: String = "Browser policy",
    ) {
        val now = System.currentTimeMillis()
        if (now - lastBlockPageAt < 1200) return
        lastBlockPageAt = now
        browserSession.invalidate()
        browserContentDirty = true
        performGlobalAction(GLOBAL_ACTION_BACK)
        try {
            startActivity(
                Intent(this, BlockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                    .putExtra(BlockActivity.EXTRA_HOST, host ?: "")
                    .putExtra(BlockActivity.EXTRA_MESSAGE, message)
                    .putExtra(BlockActivity.EXTRA_TITLE, title)
                    .putExtra(BlockActivity.EXTRA_REASON, "$source · build ${appBuildCode()}")
            )
        } catch (_: Exception) {
        }
    }

    private fun appBuildCode(): Long = try {
        @Suppress("DEPRECATION")
        packageManager.getPackageInfo(packageName, 0).versionCode.toLong()
    } catch (_: Exception) { 0L }

    private var lastContentScan = 0L
    private var lastContentTicket: BrowserPageSession.Ticket? = null

    /** Set by every browser accessibility event; the page-text walk only runs
     *  while this is set, so a page the child is merely reading costs nothing. */
    @Volatile private var browserContentDirty = true

    private fun scanPageContent(view: BrowserView, ticket: BrowserPageSession.Ticket) {
        if (!WebFilter.enabled) return
        val now = SystemClock.elapsedRealtime()
        if (now - lastContentScan < 250L) return
        val host = view.page.address.host
        if (WebFilter.isSearchEngine(host) || ContentFilter.isAllowedDomain(host)) return
        if (!browserContentDirty && ticket == lastContentTicket && now - lastContentScan < 2000L) return
        browserContentDirty = false
        lastContentScan = now
        lastContentTicket = ticket
        val matched = pageDocuments(view).firstNotNullOfOrNull { root ->
            ContentFilter.match(visiblePageText(root, view.page.packageName).lowercase(Locale.ROOT))
        } ?: return
        if (!WebFilter.enabled || !currentPageMatches(ticket) || ContentFilter.isAllowedDomain(host)) return
        val category = ContentFilter.categoryOf(matched)
            ?: WebFilter.categoryHint(host)
            ?: WebFilter.REASON_CONTENT
        showBlockPage(host, "Hare Krishna, this website may not be safe for you", source = "Page-text rule: $category")
        WebHistoryStore.recordBlocked(host, category)
        AlertLog.log(
            this, "blockedWebsite",
            "Blocked $host (page text matched \u201C$matched\u201D)",
            throttleKey = "content:$host",
            category = category,
        )
    }

    private fun pageDocuments(view: BrowserView): List<AccessibilityNodeInfo> {
        val found = ArrayList<AccessibilityNodeInfo>()
        val pending = ArrayDeque(view.roots)
        var remaining = 800
        while (pending.isNotEmpty() && remaining-- > 0) {
            val node = pending.removeFirst()
            if (!node.isVisibleToUser || node.packageName?.toString() != view.page.packageName) continue
            if (isWebDocument(node)) {
                found.add(node)
            } else {
                for (i in 0 until node.childCount) node.getChild(i)?.let { pending.add(it) }
            }
        }
        return found
    }

    private fun visiblePageText(root: AccessibilityNodeInfo, pkg: String): String {
        val out = StringBuilder()
        val pending = ArrayDeque<AccessibilityNodeInfo>()
        pending.add(root)
        var remaining = 800
        while (pending.isNotEmpty() && remaining-- > 0 && out.length < 4000) {
            val node = pending.removeFirst()
            if (!node.isVisibleToUser || node.packageName?.toString() != pkg ||
                node.isEditable || isUrlBarId(node.viewIdResourceName)
            ) continue
            val text = node.text?.toString()?.takeIf { it.isNotBlank() }
                ?: node.contentDescription?.toString()
            if (text != null) out.append(text.take(4000 - out.length)).append(' ')
            for (i in 0 until node.childCount) node.getChild(i)?.let { pending.add(it) }
        }
        return out.toString()
    }

    /**
     * Captures the browser screen for OCR in [onImageShot], which reads the
     * words rendered on the page (text the accessibility tree hides) and blocks
     * on any unsafe word. Runs only while a browser is foreground and the screen
     * is on, is heavily throttled, and uses the accessibility screenshot API
     * (API 30+), so there's no MediaProjection consent / cast icon.
     */
    private fun guardBrowserImageNow(): Boolean {
        if (!WebFilter.enabled || ProtectionMode.light) return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return false
        val view = readCurrentBrowserView()
        val ticket = browserSession.observe(view?.page)
        if (view == null || ticket == null) {
            lastFrameSig = 0L
            staticFrames = 0
            return false
        }
        val host = view.page.address.host
        if (WebFilter.isSearchEngine(host) || ContentFilter.isAllowedDomain(host)) return true
        val now = SystemClock.elapsedRealtime()
        if (imageRequest != null || now - lastImgShot < IMAGE_GUARD_MS) return true
        val bounds = pageScreenshotBounds(view) ?: return true
        if (ticket != lastOcrTicket) {
            lastFrameSig = 0L
            staticFrames = 0
            lastOcrTicket = ticket
        }
        val request = ImageRequest(ticket, bounds, now)
        lastImgShot = now
        imageRequest = request
        try {
            takeScreenshot(
                Display.DEFAULT_DISPLAY,
                mainExecutor,
                object : TakeScreenshotCallback {
                    override fun onSuccess(screenshot: ScreenshotResult) {
                        onImageShot(screenshot, request)
                    }

                    override fun onFailure(errorCode: Int) {
                        finishImageRequest(request)
                    }
                }
            )
        } catch (_: Exception) {
            finishImageRequest(request)
        }
        return true
    }

    private fun pageScreenshotBounds(view: BrowserView): Rect? {
        val documents = pageDocuments(view)
        if (documents.size != 1) return null
        val bounds = Rect().also { documents.single().getBoundsInScreen(it) }
        if (bounds.isEmpty) return null
        val visibleWindows = windows.orEmpty()
        val browserLayer = visibleWindows.firstOrNull { it.id == view.page.windowId }?.layer ?: return null
        for (window in visibleWindows) {
            if (window.layer <= browserLayer) continue
            val owner = window.root?.packageName?.toString()
            if (owner == view.page.packageName) continue
            val other = Rect().also { window.getBoundsInScreen(it) }
            if (Rect.intersects(bounds, other)) return null
        }
        return bounds
    }

    private fun isCurrentImageRequest(request: ImageRequest): Boolean {
        if (!WebFilter.enabled) return false
        if (imageRequest !== request || SystemClock.elapsedRealtime() - request.startedAt > 15_000L) return false
        val view = readCurrentBrowserView()
        if (!browserSession.isCurrent(request.ticket, view?.page) || view == null) return false
        val host = view.page.address.host
        return !ContentFilter.isAllowedDomain(host) && !WebFilter.isSearchEngine(host) &&
            pageScreenshotBounds(view) == request.bounds
    }

    private fun finishImageRequest(request: ImageRequest) {
        if (imageRequest === request) imageRequest = null
    }

    /**
     * Converts the screenshot to a software bitmap and OCRs it, reading the
     * words actually rendered on the page — catching unsafe text the
     * accessibility tree never exposes (image text, canvas- or WebGL-drawn
     * pages, obfuscated views), which is why some sites slipped past the
     * node-text scan. It only runs here (browser foreground) — never
     * system-wide.
     */
    @RequiresApi(Build.VERSION_CODES.R)
    private fun onImageShot(screenshot: ScreenshotResult, request: ImageRequest) {
        val buffer = screenshot.hardwareBuffer
        if (!isCurrentImageRequest(request)) {
            buffer.close()
            finishImageRequest(request)
            return
        }
        var working: Bitmap? = null
        var hardware: Bitmap? = null
        val bmp: Bitmap? = try {
            hardware = Bitmap.wrapHardwareBuffer(buffer, screenshot.colorSpace)
            working = hardware?.copy(Bitmap.Config.ARGB_8888, false)
            working?.let { full ->
                val crop = Rect(request.bounds)
                if (crop.intersect(0, 0, full.width, full.height)) {
                    val page = Bitmap.createBitmap(full, crop.left, crop.top, crop.width(), crop.height())
                    if (page !== full) full.recycle()
                    working = page
                } else {
                    full.recycle()
                    working = null
                }
            }
            val copy = working
            if (copy != null && copy.width > OCR_MAX_WIDTH) {
                val scaled = Bitmap.createScaledBitmap(
                    copy, OCR_MAX_WIDTH,
                    (copy.height.toLong() * OCR_MAX_WIDTH / copy.width).toInt().coerceAtLeast(1), true,
                )
                if (scaled !== copy) copy.recycle()
                scaled
            } else {
                copy
            }
        } catch (_: Exception) {
            working?.takeUnless { it.isRecycled }?.recycle()
            null
        } finally {
            hardware?.recycle()
            try {
                buffer.close()
            } catch (_: Exception) {
            }
        }
        if (bmp == null) {
            finishImageRequest(request)
            return
        }

        // Skip the OCR when the screen is unchanged since the last scan (a static
        // page) so the costly text recognition runs only on new content.
        val sig = ImageContentFilter.signature(bmp)
        if (sig != 0L && sig == lastFrameSig) {
            if (staticFrames < IMAGE_GUARD_MAX_SHIFT) staticFrames++
            bmp.recycle()
            finishImageRequest(request)
            return
        }
        staticFrames = 0

        // OCR the rendered page and block on any unsafe word ([ContentFilter]).
        try {
            textRecognizer.process(InputImage.fromBitmap(bmp, 0))
                .addOnSuccessListener { result ->
                    try {
                        if (isCurrentImageRequest(request)) {
                            lastFrameSig = sig
                            val hit = ContentFilter.match(result.text.lowercase(Locale.ROOT))
                            if (hit != null) blockOcrContent(request, hit)
                        }
                    } catch (_: Exception) {
                    }
                    bmp.recycle()
                    finishImageRequest(request)
                }
                .addOnFailureListener {
                    bmp.recycle()
                    finishImageRequest(request)
                }
        } catch (_: Exception) {
            bmp.recycle()
            finishImageRequest(request)
        }
    }

    /** Leaves the current page and logs an alert after OCR reads an unsafe word
     *  that the on-screen accessibility text tree didn't expose. */
    private fun blockOcrContent(request: ImageRequest, matched: String) {
        if (!isCurrentImageRequest(request)) return
        val host = request.ticket.page.address.host
        val category = ContentFilter.categoryOf(matched)
            ?: WebFilter.categoryHint(host)
            ?: WebFilter.REASON_CONTENT
        showBlockPage(host, "Hare Krishna, this website may not be safe for you", source = "Screenshot-text rule: $category")
        WebHistoryStore.recordBlocked(host, category)
        AlertLog.log(
            this, "blockedWebsite",
            "Blocked $host (screenshot text matched \u201C$matched\u201D)",
            throttleKey = "content:$host",
            category = category,
        )
    }

    /** Extracts a bare host from an address-bar value, or null if it's a query. */
    private fun hostOf(raw: String): String? = WebAddress.parse(raw)?.host?.removePrefix("www.")

    override fun onInterrupt() {}

    override fun onServiceConnected() {
        super.onServiceConnected()
        serviceConnected = true
        browserSession.invalidate()
        imageRequest = null
        AccessibilityController.service = this
        EnforcementService.restoreTemporaryAccessIfRecovered(this)
        TempAccessNotice.sync(this)
        // One hook covers both browser searches and the YouTube app's search
        // box: the store funnels every capture through the same de-duplicated
        // path, so an open results page alerts once rather than per event.
        WebHistoryStore.onSearch = { query, engine -> checkSearch(query, engine) }
        ChildStore.setAccessibilityStallSince(this, 0L)
        Permissions.invalidateCache()
        ytPreviewTracker.reset()
        lastFeedScanAt = 0L
        lastFeedPositionKey = null
        ytActivePlayback = false
        lastYtTickAt = 0L
        ytHandler.removeCallbacks(ytPump)
        ytHandler.postDelayed(ytPump, YT_PUMP_MS)
        ytHandler.postDelayed(browserGuard, BROWSER_GUARD_MS)
        ytHandler.postDelayed(imageGuard, IMAGE_GUARD_MS)
    }

    override fun onDestroy() {
        serviceConnected = false
        browserSession.invalidate()
        imageRequest = null
        WebHistoryStore.endVisit()
        AccessibilityController.service = null
        ytHandler.removeCallbacks(ytPump)
        ytPreviewTracker.reset()
        lastFeedScanAt = 0L
        lastFeedPositionKey = null
        ytActivePlayback = false
        lastYtTickAt = 0L
        ytHandler.removeCallbacks(browserGuard)
        ytHandler.removeCallbacks(imageGuard)
        super.onDestroy()
    }

    override fun onUnbind(intent: Intent?): Boolean {
        serviceConnected = false
        browserSession.invalidate()
        imageRequest = null
        WebHistoryStore.endVisit()
        AccessibilityController.service = null
        ytHandler.removeCallbacks(ytPump)
        ytPreviewTracker.reset()
        lastFeedScanAt = 0L
        lastFeedPositionKey = null
        ytActivePlayback = false
        lastYtTickAt = 0L
        ytHandler.removeCallbacks(browserGuard)
        ytHandler.removeCallbacks(imageGuard)
        return super.onUnbind(intent)
    }

    private companion object {
        /** Minimum gap between OCR screenshots of a chat (ms). */
        const val SHOT_INTERVAL_MS = 4000L

        /** Minimum gap between full view-tree scans for tamper / app-management
         *  screens. Keeps detection near-instant without re-walking the tree for
         *  every content-changed event while the child scrolls. */
        const val SCAN_THROTTLE_MS = 300L

        /** Minimum gap between the per-event chat / YouTube tree scans. */
        const val CAPTURE_THROTTLE_MS = 500L

        /** Faster chat scan while the child is actively scrolling WhatsApp. The
         *  floating date pill only shows during a scroll and fades ~1s after it
         *  stops, so a quicker cadence catches it before it disappears; it
         *  applies to scroll events only, so there's no cost while idle. */
        const val CHAT_SCROLL_THROTTLE_MS = 200L

        /** Conversation rows sit far deeper than a typical view tree — WhatsApp
         *  nests them 25-60 levels down. */
        const val CHAT_SCAN_MAX_DEPTH = 80

        /** Weekday separator labels, Monday first to match Calendar.MONDAY. */
        val WEEKDAYS = listOf(
            "monday", "tuesday", "wednesday", "thursday", "friday",
            "saturday", "sunday",
        )

        /** Search-box ids used by YouTube and its forks, newest first. */
        val YT_SEARCH_IDS = listOf(
            "search_edit_text", "search_bar_text", "search_box_text",
            "search_query", "search_term",
        )

        /** How much wider one side gap must be to call a chat bubble's side. */
        const val SIDE_RATIO = 1.6f

        /** A chat bubble's own time label, e.g. "10:24 pm" or "22:04". */
        val CLOCK_RE = Regex("^\\d{1,2}:\\d{2}\\s?([AaPp][Mm])?$")

        /** Max gap between YouTube captures still counted as continuous watching. */
        const val YT_MAX_GAP_MS = 15_000L
        // Foreground preview scans and watch-time ticks share a two-second cadence.
        const val YT_PUMP_MS = 2_000L
        /** How often the browser guard re-checks the address bar for blocked sites. */
        const val BROWSER_GUARD_MS = 400L
        /** How often it looks again while no browser is open. */
        const val BROWSER_IDLE_MS = 2_000L
        /** How often the browser OCR guard screenshots the browser (ms). A
         *  static page skips the OCR pass (see the frame signature), so this can
         *  stay responsive without a real battery cost. */
        const val IMAGE_GUARD_MS = 2_000L
        // 2 s -> 4 s -> 8 s while nothing on screen changes.
        const val IMAGE_GUARD_MAX_SHIFT = 2
        const val IMAGE_GUARD_MAX_MS = IMAGE_GUARD_MS shl IMAGE_GUARD_MAX_SHIFT
        const val OCR_MAX_WIDTH = 720
        /** How long a Short must stay on screen before it counts as watched. */
        const val SHORT_DWELL_MS = 3_000L

        /** Delivery-status words (in a bubble's description) that mark it outgoing. */
        val STATUS_WORDS = listOf("delivered", "read", "sent", "pending")

        /** YouTube UI labels that aren't actual video titles. */
        val YT_NOISE = setOf(
            "home", "shorts", "subscriptions", "library", "you", "search",
            "explore", "trending", "notifications", "downloads", "history",
        )

        /** YouTube Shorts (reel) container view ids — presence means Shorts. */
        val REEL_IDS = listOf(
            "reel_player_page_container",
            "reel_recycler",
            "reel_watch_player",
            "reel_player_underlay",
            "shorts_video_cell",
        )

        /** Matches like/view/comment/subscriber counts so they aren't taken as
         *  a Shorts caption/title. */
        val YT_COUNT = Regex(
            "\\d+([.,]\\d+)?\\s*[kmb]?\\s*(likes?|views?|comments?|subscribers?|shares?)",
            RegexOption.IGNORE_CASE,
        )

        // Address-bar view ids across common browsers. Bare ids are prefixed
        // with the current package; fully-qualified ids are used as-is.
        val URL_BAR_IDS = listOf(
            "url_bar", // Chrome, Brave, Edge, most Chromium browsers
            "com.android.chrome:id/url_bar",
            "org.mozilla.firefox:id/mozac_browser_toolbar_url_view",
            "org.mozilla.focus:id/mozac_browser_toolbar_url_view",
            "com.sec.android.app.sbrowser:id/location_bar_edit_text",
            "com.opera.browser:id/url_field",
            "com.opera.mini.native:id/url_field",
            "com.microsoft.emmx:id/url_bar",
            "location_bar_edit_text",
            "url_field",
        )

        /** Conversation-view ids used to scrape visible chat text per app. */
        data class ChatIds(
            val messageId: String,
            val titleId: String,
            val dateId: String,
            val subtitleId: String,
            val statusId: String,
            val dividerId: String,
        )

        val CHAT_SCRAPE: Map<String, ChatIds> = mapOf(
            "com.whatsapp" to ChatIds(
                "com.whatsapp:id/message_text",
                "com.whatsapp:id/conversation_contact_name",
                "com.whatsapp:id/date",
                "com.whatsapp:id/conversation_contact_status",
                "com.whatsapp:id/status",
                "com.whatsapp:id/conversation_row_date_divider",
            ),
            "com.whatsapp.w4b" to ChatIds(
                "com.whatsapp.w4b:id/message_text",
                "com.whatsapp.w4b:id/conversation_contact_name",
                "com.whatsapp.w4b:id/date",
                "com.whatsapp.w4b:id/conversation_contact_status",
                "com.whatsapp.w4b:id/status",
                "com.whatsapp.w4b:id/conversation_row_date_divider",
            ),
        )

        /** Settings / installer packages where tamper screens can appear. */
        val SENSITIVE_PACKAGES = setOf(
            "com.android.settings",
            "com.android.packageinstaller",
            "com.google.android.packageinstaller",
            "com.miui.packageinstaller",
            "com.oplus.packageinstaller",
            "com.coloros.packageinstaller",
            "com.samsung.android.packageinstaller",
        )

        /** Words that mark a deactivate-admin / uninstall / disable screen. */
        val DANGER_KEYWORDS = listOf(
            "deactivate", "uninstall", "device admin", "device administrator",
            "turn off", "disable", "remove", "force stop",
        )

        /** Exact toolbar badge content-descriptions shown ONLY in an active
         *  private/incognito tab (not in menus). */
        val INCOGNITO_BADGES = setOf(
            "incognito", "private", "private tab", "secret mode",
        )

        /** Sentences that appear only on a private/incognito New-Tab page —
         *  never in a menu — so we detect a real private session, not the
         *  "New incognito tab" menu item. */
        val PRIVATE_MARKERS = listOf(
            "you’ve gone incognito", "you've gone incognito",
            "you have gone incognito",
            "you’re browsing privately", "you're browsing privately",
            "you’re in a private", "you're in a private",
            "now you can browse privately", "you can browse privately",
            "you are browsing privately",
        )

        /** Markers of the Settings "App info" page (any app). Two+ ⇒ app-info. */
        val APP_INFO_MARKERS = listOf(
            "uninstall", "force stop", "app info", "app details",
            "storage & cache", "storage and cache", "clear data",
            "clear storage", "open by default", "disable app",
        )
    }
}
