package com.kasinath.bsync.service

import android.app.Notification
import android.content.pm.PackageManager
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import com.kasinath.bsync.data.BSyncPreferences
import com.kasinath.bsync.protocol.BSyncEventType
import com.kasinath.bsync.protocol.BSyncPayload
import java.util.concurrent.ConcurrentHashMap

class BSyncNotificationListener : NotificationListenerService() {

    private companion object {
        const val DEDUP_WINDOW_MS = 3_000L
    }

    private val recentNotifications = ConcurrentHashMap<String, Long>()

    override fun onListenerConnected() {
        super.onListenerConnected()
        if (BSyncPreferences.isSyncEnabled(this)) {
            BSyncForegroundService.startIfPermitted(applicationContext)
        }
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        val statusBarNotification = sbn ?: return
        if (!BSyncPreferences.isSyncEnabled(this)) return

        // Avoid mirroring BSync's own persistent foreground service notification.
        if (statusBarNotification.packageName == packageName) return

        val notification = statusBarNotification.notification ?: return

        // Ignore group summary notifications (e.g., WhatsApp "2 new messages" container banners).
        if ((notification.flags and Notification.FLAG_GROUP_SUMMARY) != 0) return

        val extras = notification.extras ?: return

        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim().orEmpty()
        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()?.trim()
        val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.trim()
        val textLines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
            ?.mapNotNull { it?.toString()?.trim()?.takeIf { line -> line.isNotEmpty() } }
            ?.joinToString("\n")
            ?.trim()

        val body = when {
            !bigText.isNullOrEmpty() -> bigText
            !text.isNullOrEmpty() -> text
            !textLines.isNullOrEmpty() -> textLines
            else -> ""
        }

        if (title.isEmpty() && body.isEmpty()) return

        // If this is an active incoming call notification, enrich the Dynamic Call pill instead of duplicating.
        if (notification.category == Notification.CATEGORY_CALL) {
            val handledAsActiveCall = CallStateCoordinator.onIncomingCallNotification(title, body)
            if (handledAsActiveCall) return
        }

        val now = System.currentTimeMillis()
        val dedupKey = "${statusBarNotification.packageName}|$title|${text ?: body}"
        if (isDuplicateWithinWindow(dedupKey, now)) return

        val appName = resolveAppLabel(statusBarNotification.packageName)
        val payload = BSyncPayload(
            id = statusBarNotification.key ?: "${statusBarNotification.packageName}:${statusBarNotification.id}",
            type = BSyncEventType.NOTIFICATION,
            appName = appName,
            title = title,
            body = body,
            timestamp = statusBarNotification.postTime.takeIf { it > 0 } ?: now
        )

        BSyncEventBus.emit(payload)
    }

    private fun isDuplicateWithinWindow(dedupKey: String, nowMs: Long): Boolean {
        recentNotifications.entries.removeIf { (_, timestamp) -> (nowMs - timestamp) >= DEDUP_WINDOW_MS }
        val previousTimestamp = recentNotifications.putIfAbsent(dedupKey, nowMs)
        if (previousTimestamp != null && (nowMs - previousTimestamp) < DEDUP_WINDOW_MS) {
            return true
        }
        recentNotifications[dedupKey] = nowMs
        return false
    }

    private fun resolveAppLabel(pkgName: String): String {
        return try {
            val appInfo = packageManager.getApplicationInfo(pkgName, 0)
            packageManager.getApplicationLabel(appInfo).toString().ifBlank { pkgName }
        } catch (_: PackageManager.NameNotFoundException) {
            pkgName
        }
    }
}
