package com.kasinath.bsync.service

import java.util.concurrent.ConcurrentHashMap

/**
 * Normalizes and deduplicates rapidly reposted notifications (such as WhatsApp group alerts
 * posted simultaneously as "<Group>: <Sender> | <Message>" and "<Group> | <Sender>: <Message>")
 * within a configurable sliding time window.
 */
class NotificationDeduplicator(
    private val windowMs: Long = DEFAULT_WINDOW_MS
) {
    companion object {
        const val DEFAULT_WINDOW_MS = 4_000L
    }

    private val recentNotifications = ConcurrentHashMap<String, Long>()

    fun shouldEmit(packageName: String, title: String, body: String, nowMs: Long): Boolean {
        val key = buildNormalizedKey(packageName, title, body)
        recentNotifications.entries.removeIf { (_, timestamp) -> (nowMs - timestamp) >= windowMs }

        var accepted = false
        recentNotifications.compute(key) { _, existingTimestamp ->
            if (existingTimestamp != null && (nowMs - existingTimestamp) < windowMs) {
                accepted = false
                existingTimestamp
            } else {
                accepted = true
                nowMs
            }
        }
        return accepted
    }

    internal fun buildNormalizedKey(packageName: String, title: String, body: String): String {
        val trimmedTitle = title.trim()
        val trimmedBody = body.trim()

        val titleHasColon = trimmedTitle.contains(": ")
        val normalizedTitle = if (titleHasColon) {
            trimmedTitle.substringBefore(": ").trim()
        } else {
            trimmedTitle
        }

        val normalizedBody = if (!titleHasColon && trimmedBody.contains(": ")) {
            trimmedBody.substringAfter(": ").trim()
        } else {
            trimmedBody
        }

        return "$packageName|$normalizedTitle|$normalizedBody"
    }
}
