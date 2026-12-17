package com.kasinath.bsync.service

import android.accessibilityservice.AccessibilityService
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.accessibility.AccessibilityEvent
import com.kasinath.bsync.ble.BleServerStatus
import com.kasinath.bsync.data.BSyncPreferences
import com.kasinath.bsync.ui.ClipboardReaderActivity

class BSyncClipboardAccessibilityService : AccessibilityService() {

    private val mainHandler = Handler(Looper.getMainLooper())
    private var clipboardManager: ClipboardManager? = null
    private var isListenerRegistered = false

    private var lastClipTriggerElapsedMs: Long = 0L
    private var lastEventTriggerElapsedMs: Long = 0L
    private var hadActiveSelection: Boolean = false

    private val delayedEventTriggerRunnable = Runnable {
        if (!shouldCaptureClipboard()) return@Runnable
        val now = SystemClock.elapsedRealtime()
        if (now - lastEventTriggerElapsedMs < DEBOUNCE_MS) return@Runnable
        if (now - lastClipTriggerElapsedMs < DEBOUNCE_MS) return@Runnable
        lastEventTriggerElapsedMs = now
        captureOrLaunchReader()
    }

    private val primaryClipListener = ClipboardManager.OnPrimaryClipChangedListener {
        if (!shouldCaptureClipboard()) return@OnPrimaryClipChangedListener
        mainHandler.removeCallbacks(delayedEventTriggerRunnable)

        val directText = readPrimaryClipboardText()
        if (!directText.isNullOrBlank()) {
            BSyncForegroundService.sendClipboardText(applicationContext, directText, force = false)
            return@OnPrimaryClipChangedListener
        }

        val now = SystemClock.elapsedRealtime()
        if (now - lastClipTriggerElapsedMs < DEBOUNCE_MS) return@OnPrimaryClipChangedListener
        lastClipTriggerElapsedMs = now
        launchClipboardReader()
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        val manager = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
        clipboardManager = manager
        if (manager != null && !isListenerRegistered) {
            manager.addPrimaryClipChangedListener(primaryClipListener)
            isListenerRegistered = true
        }
        if (BSyncPreferences.isSyncEnabled(this)) {
            BSyncForegroundService.startIfPermitted(applicationContext)
        }
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null || !shouldCaptureClipboard()) return

        when (event.eventType) {
            AccessibilityEvent.TYPE_VIEW_CLICKED -> {
                if (isCopyActionEvent(event)) {
                    scheduleDelayedEventTrigger()
                }
            }
            AccessibilityEvent.TYPE_VIEW_TEXT_SELECTION_CHANGED -> {
                val isCursorOnlyMove =
                    event.fromIndex >= 0 && event.toIndex >= 0 && event.fromIndex == event.toIndex
                if (!isCursorOnlyMove || hadActiveSelection) {
                    hadActiveSelection =
                        event.fromIndex >= 0 && event.toIndex >= 0 && event.fromIndex != event.toIndex
                    scheduleDelayedEventTrigger()
                }
            }
        }
    }

    override fun onInterrupt() {
        // No-op
    }

    override fun onUnbind(intent: Intent?): Boolean {
        cleanup()
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        cleanup()
        super.onDestroy()
    }

    private fun shouldCaptureClipboard(): Boolean {
        if (!BSyncPreferences.isSyncEnabled(this)) return false
        if (!BSyncPreferences.isClipboardSyncEnabled(this)) return false
        if (!BSyncForegroundService.isBluetoothAvailable(this)) return false
        if (BSyncForegroundService.bleStatus.value.status != BleServerStatus.CONNECTED) return false
        if (BSyncForegroundService.isRecentMacClipboardWrite()) return false
        return true
    }

    private fun isCopyActionEvent(event: AccessibilityEvent): Boolean {
        if (event.contentDescription?.toString()?.contains("copy", ignoreCase = true) == true) {
            return true
        }
        return event.text.any { it?.toString()?.contains("copy", ignoreCase = true) == true }
    }

    private fun scheduleDelayedEventTrigger() {
        mainHandler.removeCallbacks(delayedEventTriggerRunnable)
        mainHandler.postDelayed(delayedEventTriggerRunnable, EVENT_TRIGGER_DELAY_MS)
    }

    private fun captureOrLaunchReader() {
        val directText = readPrimaryClipboardText()
        if (!directText.isNullOrBlank()) {
            BSyncForegroundService.sendClipboardText(applicationContext, directText, force = false)
            return
        }
        launchClipboardReader()
    }

    private fun launchClipboardReader() {
        val intent = Intent(this, ClipboardReaderActivity::class.java).addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_NO_ANIMATION or
                Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS
        )
        runCatching { startActivity(intent) }
    }

    private fun readPrimaryClipboardText(): String? {
        val manager = clipboardManager ?: return null
        val clip = runCatching { manager.primaryClip }.getOrNull() ?: return null
        if (clip.itemCount == 0) return null
        return clip.getItemAt(0).coerceToText(this)?.toString()?.takeIf { it.isNotBlank() }
    }

    private fun cleanup() {
        mainHandler.removeCallbacks(delayedEventTriggerRunnable)
        hadActiveSelection = false
        if (isListenerRegistered) {
            runCatching { clipboardManager?.removePrimaryClipChangedListener(primaryClipListener) }
            isListenerRegistered = false
        }
    }

    companion object {
        private const val DEBOUNCE_MS = 500L
        private const val EVENT_TRIGGER_DELAY_MS = 150L
    }
}
