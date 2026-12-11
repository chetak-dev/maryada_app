package com.guardnest.kid

import org.junit.After
import org.junit.Assert.*
import org.junit.Test

class AppAccessPolicyTest {
    private val own = "com.guardnest.kid"
    private val chrome = "com.android.chrome"
    private val whatsapp = "com.whatsapp"
    private val youtube = "com.google.android.youtube"
    private val banking = "com.phonepe.app"
    private val healthy = AppMonitoringState(true, true)

    @After
    fun resetBrowsers() = Pkgs.updateBrowserInventory(emptySet())

    private fun reason(pkg: String, state: AppMonitoringState = healthy, blocked: Set<String> = emptySet()) =
        AppAccessPolicy.reason(pkg, own, blocked, state)

    private fun confirmed(vararg blocked: String) = ExplicitAppRulesSnapshot("family", "child")
        .withFamilySnapshot(blocked.toSet(), confirmed = true)
        .withChildSnapshot(emptySet(), confirmed = true)

    @Test
    fun `healthy monitoring leaves Chrome WhatsApp YouTube and unrelated apps usable`() {
        for (pkg in listOf(chrome, whatsapp, youtube, banking, "com.example.calculator")) {
            assertNull(pkg, reason(pkg))
        }
    }

    @Test
    fun `missing accessibility restricts only the supported browser chat and video apps`() {
        val missing = AppMonitoringState(false, true)
        for (pkg in listOf(chrome, whatsapp, "com.whatsapp.w4b", youtube, "app.revanced.android.youtube")) {
            assertEquals(pkg, AppRestriction.ACCESSIBILITY, reason(pkg, missing))
        }
        for (pkg in listOf(banking, "com.example.calculator", "com.example.notes", "com.google.android.youtube.music")) {
            assertNull(pkg, reason(pkg, missing))
        }
    }

    @Test
    fun `missing notification access locks chat and video but not Chrome or banking`() {
        val missing = AppMonitoringState(true, false)
        assertEquals(AppRestriction.NOTIFICATIONS, reason(whatsapp, missing))
        assertEquals(AppRestriction.NOTIFICATIONS, reason(youtube, missing))
        assertNull(reason(chrome, missing))
        assertNull(reason(banking, missing))
    }

    @Test
    fun `missing both permissions never means lock every app`() {
        val missing = AppMonitoringState(false, false)
        assertNull(reason(banking, missing))
        assertNull(reason("com.example.calendar", missing))
        assertEquals(AppRestriction.ACCESSIBILITY, reason(chrome, missing))
    }

    @Test
    fun `explicit parent blocks remain during banking and after permissions are restored`() {
        for (state in listOf(healthy, AppMonitoringState(false, false))) {
            for (pkg in listOf(banking, chrome, whatsapp, youtube)) {
                assertEquals(pkg, AppRestriction.PARENT, reason(pkg, state, setOf(pkg)))
            }
        }
    }

    @Test
    fun `other browsers are blocked by default`() {
        for (browser in Pkgs.BROWSERS - chrome) {
            assertEquals(browser, AppRestriction.OTHER_BROWSER, reason(browser))
            assertEquals(browser, AppRestriction.OTHER_BROWSER, reason(browser, AppMonitoringState(false, false)))
        }
        assertEquals("Browser not allowed", AppRestriction.OTHER_BROWSER.title)
    }

    @Test
    fun `site admin can allow other browsers while parent and permission locks still apply`() {
        val firefox = "org.mozilla.firefox"
        val open = BrowserAccess(blockUnlisted = false)
        assertNull(reason(firefox, AppMonitoringState(true, true, open)))
        assertEquals(AppRestriction.ACCESSIBILITY, reason(firefox, AppMonitoringState(false, true, open)))
        assertEquals(AppRestriction.PARENT, reason(firefox, AppMonitoringState(true, true, open), setOf(firefox)))
        val installed = setOf(chrome, firefox)
        val allowed = AppMonitoringState(true, true, open)
        assertEquals(emptySet<String>(), AppAccessPolicy.automaticBlocks(installed, own, allowed))
        assertEquals(setOf(firefox), AppAccessPolicy.releasable(setOf(firefox),
            AppAccessPolicy.automaticBlocks(installed, own, allowed), confirmed()))
    }

    @Test
    fun `site admin can choose individual browsers including Chrome`() {
        val firefox = "org.mozilla.firefox"
        val brave = "com.brave.browser"
        val choice = AppMonitoringState(true, true, BrowserAccess(allowed = setOf(firefox), blocked = setOf(chrome)))
        assertNull(reason(firefox, choice))
        assertEquals(AppRestriction.OTHER_BROWSER, reason(chrome, choice))
        assertEquals(AppRestriction.OTHER_BROWSER, reason(brave, choice))
        val openExceptBrave = AppMonitoringState(true, true, BrowserAccess(blockUnlisted = false, blocked = setOf(brave)))
        assertEquals(AppRestriction.OTHER_BROWSER, reason(brave, openExceptBrave))
        assertNull(reason(firefox, openExceptBrave))
        assertNull(reason(banking, AppMonitoringState(true, true, BrowserAccess(blocked = setOf(banking)))))
    }

    @Test
    fun `detected new browser is blocked but a bank with browser in its package is not guessed`() {
        val detected = "com.example.internet"
        Pkgs.updateBrowserInventory(setOf(detected))
        assertEquals(AppRestriction.OTHER_BROWSER, reason(detected))
        assertNull(reason("com.bank.browserauth", AppMonitoringState(false, false)))
    }

    @Test
    fun `settings phone launcher and Maryada remain accessible for recovery`() {
        for (pkg in listOf(own, "com.android.settings", "com.android.dialer", "com.android.launcher", "com.android.systemui")) {
            assertNull(pkg, reason(pkg, AppMonitoringState(false, false)))
        }
    }

    @Test
    fun `device-owner targets are only installed relevant apps`() {
        val installed = setOf(chrome, youtube, whatsapp, banking, "org.mozilla.firefox", "com.example.notes")
        assertEquals(setOf(chrome, youtube, whatsapp, "org.mozilla.firefox"),
            AppAccessPolicy.automaticBlocks(installed, own, AppMonitoringState(false, false)))
        assertEquals(setOf("org.mozilla.firefox"), AppAccessPolicy.automaticBlocks(installed, own, healthy))
    }

    @Test
    fun `restoration releases automatic restrictions without unsuspending parent blocks or other browsers`() {
        val suspended = setOf(chrome, whatsapp, youtube, "org.mozilla.firefox")
        val automatic = AppAccessPolicy.automaticBlocks(suspended, own, healthy)
        assertEquals(setOf(chrome, whatsapp),
            AppAccessPolicy.releasable(suspended, automatic, confirmed(youtube)))
    }

    @Test
    fun `unknown rules cannot release a possibly parent-blocked app`() {
        assertEquals(emptySet<String>(), AppAccessPolicy.releasable(
            setOf(chrome, youtube), emptySet(), ExplicitAppRulesSnapshot("family", "child"),
        ))
    }

    @Test
    fun `legacy blanket cleanup preserves new selective restrictions`() {
        val legacy = setOf(banking, "com.example.notes", chrome, youtube)
        val current = setOf(chrome, youtube)
        assertEquals(setOf(banking, "com.example.notes"), confirmed().legacyReleaseCandidates(legacy, current))
    }
}