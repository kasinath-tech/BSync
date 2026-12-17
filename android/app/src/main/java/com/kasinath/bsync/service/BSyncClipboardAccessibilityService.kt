package com.kasinath.bsync.service

import android.accessibilityservice.AccessibilityService
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.PixelFormat
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import com.kasinath.bsync.ble.BleServerStatus
import com.kasinath.bsync.data.BSyncPreferences

class BSyncClipboardAccessibilityService : AccessibilityService() {

    private val mainHandler = Handler(Looper.getMainLooper())
    private var clipboardManager: ClipboardManager? = null
    private var windowManager: WindowManager? = null
    private var isListenerRegistered = false

    @Volatile
    private var pendingClipCapture = false
    private var activeOverlayView: View? = null

    private val overlayTimeoutRunnable = Runnable {
        finishOverlayCapture()
    }

    private val primaryClipListener = ClipboardManager.OnPrimaryClipChangedListener {
        if (!shouldCaptureClipboard()) {
            pendingClipCapture = false
            return@OnPrimaryClipChangedListener
        }
        pendingClipCapture = true
        captureClipboard()
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        clipboardManager = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
        windowManager = getSystemService(Context.WINDOW_SERVICE) as? WindowManager

        val manager = clipboardManager
        if (manager != null && !isListenerRegistered) {
            manager.addPrimaryClipChangedListener(primaryClipListener)
            isListenerRegistered = true
        }
        if (BSyncPreferences.isSyncEnabled(this)) {
            BSyncForegroundService.startIfPermitted(applicationContext)
        }
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        val type = event?.eventType ?: return
        if (type != AccessibilityEvent.TYPE_VIEW_TEXT_SELECTION_CHANGED &&
            type != AccessibilityEvent.TYPE_VIEW_CLICKED
        ) {
            return
        }
        if (pendingClipCapture && shouldCaptureClipboard()) {
            captureClipboard()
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

    private fun captureClipboard() {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post { captureClipboard() }
            return
        }
        if (!shouldCaptureClipboard()) {
            pendingClipCapture = false
            return
        }

        val directText = readPrimaryClipboardText()
        if (!directText.isNullOrEmpty()) {
            pendingClipCapture = false
            BSyncForegroundService.sendClipboardText(applicationContext, directText, force = false)
            return
        }

        attachFocusOverlayForClipboardRead()
    }

    private fun attachFocusOverlayForClipboardRead() {
        val wm = windowManager ?: return
        if (activeOverlayView != null) return

        val overlayView = FocusCaptureView(this) {
            if (activeOverlayView != null) {
                finishOverlayCapture()
            }
        }

        val params = WindowManager.LayoutParams(
            1,
            1,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = 0
            y = 0
        }

        val added = runCatching {
            wm.addView(overlayView, params)
            overlayView.requestFocus()
            true
        }.getOrDefault(false)

        if (!added) {
            return
        }

        activeOverlayView = overlayView
        mainHandler.removeCallbacks(overlayTimeoutRunnable)
        mainHandler.postDelayed(overlayTimeoutRunnable, OVERLAY_TIMEOUT_MS)
    }

    private fun finishOverlayCapture() {
        mainHandler.removeCallbacks(overlayTimeoutRunnable)
        val overlay = activeOverlayView ?: return
        overlay.post {
            val text = readPrimaryClipboardText()
            removeOverlayImmediate(overlay)
            pendingClipCapture = false
            if (!text.isNullOrEmpty() && shouldCaptureClipboard()) {
                BSyncForegroundService.sendClipboardText(applicationContext, text, force = false)
            }
        }
    }

    private fun removeOverlayImmediate(overlay: View? = activeOverlayView) {
        mainHandler.removeCallbacks(overlayTimeoutRunnable)
        if (overlay != null) {
            runCatching { windowManager?.removeViewImmediate(overlay) }
        }
        if (activeOverlayView === overlay) {
            activeOverlayView = null
        }
    }

    private fun readPrimaryClipboardText(): String? {
        val manager = clipboardManager ?: return null
        val clip = runCatching { manager.primaryClip }.getOrNull() ?: return null
        if (clip.itemCount == 0) return null
        return clip.getItemAt(0).coerceToText(this)?.toString()?.takeIf { it.isNotEmpty() }
    }

    private fun cleanup() {
        pendingClipCapture = false
        removeOverlayImmediate()
        if (isListenerRegistered) {
            runCatching { clipboardManager?.removePrimaryClipChangedListener(primaryClipListener) }
            isListenerRegistered = false
        }
    }

    private class FocusCaptureView(
        context: Context,
        private val onFocusGained: () -> Unit
    ) : View(context) {
        private var triggered = false

        init {
            alpha = 0f
            isFocusable = true
            isFocusableInTouchMode = true
        }

        override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
            super.onWindowFocusChanged(hasWindowFocus)
            if (hasWindowFocus && !triggered) {
                triggered = true
                onFocusGained()
            }
        }
    }

    companion object {
        private const val OVERLAY_TIMEOUT_MS = 80L
    }
}
