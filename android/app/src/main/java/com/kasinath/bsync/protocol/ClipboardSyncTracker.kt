package com.kasinath.bsync.protocol

import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.zip.Deflater
import java.util.zip.Inflater

object ClipboardSyncHelper {
    fun capUtf8(text: String, maxBytes: Int = BSyncProtocol.MAX_CLIPBOARD_BYTES): String {
        if (maxBytes <= 0 || text.isEmpty()) return ""
        if (text.toByteArray(Charsets.UTF_8).size <= maxBytes) {
            return text
        }
        var byteCount = 0
        var i = 0
        while (i < text.length) {
            val codePoint = text.codePointAt(i)
            val charLen = Character.charCount(codePoint)
            val utf8Len = when {
                codePoint <= 0x7F -> 1
                codePoint <= 0x7FF -> 2
                codePoint <= 0xFFFF -> 3
                else -> 4
            }
            if (byteCount + utf8Len > maxBytes) break
            byteCount += utf8Len
            i += charLen
        }
        return text.substring(0, i)
    }

    fun sha256Hex(text: String): String {
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(text.toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(it) }
    }

    fun isOtpCode(text: String): Boolean {
        val trimmed = text.trim()
        if (trimmed.length !in 4..8) return false
        return trimmed.all { it in '0'..'9' }
    }

    fun compressZlib(data: ByteArray): ByteArray? {
        if (data.isEmpty()) return null
        val deflater = Deflater()
        return try {
            deflater.setInput(data)
            deflater.finish()
            val out = ByteArrayOutputStream(data.size)
            val buffer = ByteArray(1024)
            while (!deflater.finished()) {
                val count = deflater.deflate(buffer)
                if (count == 0 && deflater.needsInput()) break
                if (count > 0) out.write(buffer, 0, count)
            }
            out.toByteArray()
        } catch (_: Throwable) {
            null
        } finally {
            deflater.end()
        }
    }

    fun decompressZlib(
        data: ByteArray,
        maxOutputBytes: Int = BSyncProtocol.MAX_CLIPBOARD_BYTES * 2
    ): ByteArray? {
        if (data.isEmpty() || maxOutputBytes <= 0) return null
        val inflater = Inflater()
        return try {
            inflater.setInput(data)
            val out = ByteArrayOutputStream()
            val buffer = ByteArray(1024)
            while (!inflater.finished()) {
                val count = inflater.inflate(buffer)
                if (count > 0) {
                    if (out.size() + count > maxOutputBytes) return null
                    out.write(buffer, 0, count)
                } else if (inflater.needsInput() || inflater.needsDictionary()) {
                    break
                }
            }
            if (!inflater.finished() || out.size() == 0) null else out.toByteArray()
        } catch (_: Throwable) {
            null
        } finally {
            inflater.end()
        }
    }
}

/**
 * Tracks the last sent and received clipboard SHA-256 hashes to prevent BLE sync loops.
 */
class ClipboardSyncTracker {
    private val lock = Any()
    private var lastSentHash: String? = null
    private var lastReceivedHash: String? = null

    fun prepareOutgoing(text: String, force: Boolean = false): String? {
        val capped = ClipboardSyncHelper.capUtf8(text)
        if (capped.isEmpty()) return null
        val hash = ClipboardSyncHelper.sha256Hex(capped)

        synchronized(lock) {
            if (!force && (hash == lastSentHash || hash == lastReceivedHash)) {
                return null
            }
            lastSentHash = hash
            if (lastReceivedHash != hash) {
                lastReceivedHash = null
            }
            return capped
        }
    }

    fun acceptIncoming(text: String): String? {
        val capped = ClipboardSyncHelper.capUtf8(text)
        if (capped.isEmpty()) return null
        val hash = ClipboardSyncHelper.sha256Hex(capped)

        synchronized(lock) {
            if (hash == lastSentHash || hash == lastReceivedHash) {
                return null
            }
            lastReceivedHash = hash
            if (lastSentHash != hash) {
                lastSentHash = null
            }
            return capped
        }
    }

    fun matchesLastReceivedHash(hash: String): Boolean {
        synchronized(lock) {
            return lastReceivedHash == hash
        }
    }

    fun clearIfMatching(hash: String) {
        synchronized(lock) {
            if (lastSentHash == hash) {
                lastSentHash = null
            }
            if (lastReceivedHash == hash) {
                lastReceivedHash = null
            }
        }
    }

    fun reset() {
        synchronized(lock) {
            lastSentHash = null
            lastReceivedHash = null
        }
    }
}
