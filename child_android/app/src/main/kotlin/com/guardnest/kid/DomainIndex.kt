package com.guardnest.kid

import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.InputStream
import java.io.OutputStream

/**
 * A domain list held as sorted 64-bit hashes instead of strings.
 *
 * The community lists run to hundreds of thousands of names; as a
 * `HashSet<String>` that is tens of megabytes on a low-end phone, which is
 * why they used to be cut off at 40 000 entries — and why a plainly adult
 * site could be missing. Eight bytes per domain lets every list load whole.
 * A false positive needs two names to share a 64-bit hash, which at this
 * scale is a one-in-billions event.
 */
class DomainIndex private constructor(private val hashes: LongArray) {

    val size: Int get() = hashes.size

    fun contains(domain: String): Boolean =
        hashes.binarySearch(hash(domain)) >= 0

    /** True if [host] or any parent domain of it is listed. */
    fun containsSuffix(host: String): Boolean {
        var h = host
        while (true) {
            if (contains(h)) return true
            val dot = h.indexOf('.')
            if (dot < 0) return false
            h = h.substring(dot + 1)
        }
    }

    fun writeTo(out: OutputStream) {
        DataOutputStream(out.buffered()).use { d ->
            d.writeInt(MAGIC)
            d.writeInt(hashes.size)
            for (h in hashes) d.writeLong(h)
        }
    }

    fun writeTo(file: File) {
        val tmp = File(file.path + ".tmp")
        tmp.outputStream().use { writeTo(it) }
        if (!tmp.renameTo(file)) {
            file.delete()
            tmp.renameTo(file)
        }
    }

    /** Collects domains, then sorts and dedups once into an index. */
    class Builder(private val limit: Int) {
        private var buf = LongArray(4096)
        var count = 0
            private set

        val isFull: Boolean get() = count >= limit

        fun add(domain: String) {
            if (count >= limit) return
            if (count == buf.size) buf = buf.copyOf(buf.size * 2)
            buf[count++] = hash(domain)
        }

        fun build(): DomainIndex {
            val sorted = buf.copyOf(count)
            sorted.sort()
            var n = 0
            for (i in sorted.indices) {
                if (i == 0 || sorted[i] != sorted[i - 1]) sorted[n++] = sorted[i]
            }
            return DomainIndex(sorted.copyOf(n))
        }
    }

    companion object {
        private const val MAGIC = 0x4D444931 // "MDI1"

        val EMPTY = DomainIndex(LongArray(0))

        /** FNV-1a over the UTF-16 code units; domains are ASCII in practice. */
        fun hash(s: String): Long {
            var h = -0x340d631b7bdddcdbL // FNV offset basis
            for (i in 0 until s.length) {
                h = h xor s[i].code.toLong()
                h *= 0x100000001b3L
            }
            return h
        }

        fun readFrom(input: InputStream): DomainIndex? {
            return try {
                DataInputStream(input.buffered()).use { d ->
                    if (d.readInt() != MAGIC) return null
                    val n = d.readInt()
                    if (n < 0 || n > 50_000_000) return null
                    val arr = LongArray(n)
                    for (i in 0 until n) arr[i] = d.readLong()
                    // Written sorted; a corrupt file must not pass as a list.
                    for (i in 1 until n) if (arr[i] < arr[i - 1]) return null
                    DomainIndex(arr)
                }
            } catch (_: Exception) {
                null
            }
        }

        fun readFrom(file: File): DomainIndex? =
            if (file.exists()) file.inputStream().use { readFrom(it) } else null
    }
}
