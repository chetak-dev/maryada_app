package com.guardnest.kid

import java.net.IDN
import java.net.URI
import java.util.Locale

internal data class WebAddress(val host: String, val key: String) {
    companion object {
        fun parse(raw: String): WebAddress? {
            val value = raw.trim()
            if (value.isEmpty() || value.any { it.isWhitespace() || it.isISOControl() }) return null
            if ('@' in value && !value.contains("://")) return null
            return try {
                val uri = URI(if (value.contains("://")) value else "https://$value")
                if (uri.scheme.lowercase(Locale.ROOT) !in setOf("http", "https")) return null
                val authority = uri.rawAuthority?.substringAfterLast('@') ?: return null
                if ('[' in authority) return null
                val host = normalizeHost(authority.substringBefore(':')) ?: return null
                val port = if (':' in authority) {
                    authority.substringAfter(':').toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
                } else null
                val path = uri.rawPath.orEmpty().ifEmpty { "/" }
                val key = host + (port?.let { ":$it" } ?: "") + path +
                    (uri.rawQuery?.let { "?$it" } ?: "") + (uri.rawFragment?.let { "#$it" } ?: "")
                WebAddress(host, key)
            } catch (_: IllegalArgumentException) {
                null
            } catch (_: java.net.URISyntaxException) {
                null
            }
        }

        fun normalizeHost(value: String): String? {
            if (value.isEmpty() || value.any { it.isWhitespace() || it in "/\\:@?#%" }) return null
            val host = try {
                IDN.toASCII(value.trimEnd('.'), IDN.USE_STD3_ASCII_RULES).lowercase(Locale.ROOT)
            } catch (_: IllegalArgumentException) {
                return null
            }
            val labels = host.split('.')
            if (host.length > 253 || labels.size < 2 || labels.any { it.isEmpty() || it.length > 63 }) return null
            return host
        }
    }
}

internal data class BrowserPage(val packageName: String, val windowId: Int, val address: WebAddress)

internal object BrowserNodePolicy {
    fun isAddressField(
        browserPackage: String,
        nodePackage: String?,
        visible: Boolean,
        insideDocument: Boolean,
        knownToolbarId: Boolean,
        editable: Boolean,
    ): Boolean = nodePackage == browserPackage && visible && !insideDocument && (knownToolbarId || editable)

    fun selectAddress(
        activeWindow: Int,
        focusedWindow: Int?,
        candidates: List<Pair<Int, WebAddress>>,
    ): Pair<Int, WebAddress>? {
        val active = candidates.filter { it.first == activeWindow }
        val focused = candidates.filter { it.first == focusedWindow }
        val preferred = active.ifEmpty { focused.ifEmpty { candidates } }
        return if (preferred.map { it.second }.distinct().size == 1) preferred.first() else null
    }
}

internal class BrowserPageSession {
    data class Ticket(val page: BrowserPage, val generation: Long)

    private var current: BrowserPage? = null
    private var generation = 0L

    fun observe(page: BrowserPage?): Ticket? {
        if (page != current) {
            generation++
            current = page
        }
        return page?.let { Ticket(it, generation) }
    }

    fun invalidate() {
        generation++
        current = null
    }

    fun isCurrent(ticket: Ticket, page: BrowserPage?): Boolean = observe(page) == ticket
}