package com.kasinath.bsync.service

import android.accessibilityservice.AccessibilityService
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.view.accessibility.AccessibilityEvent
import com.kasinath.bsync.data.BSyncPreferences

class BSyncClipboardAccessibilityService : AccessibilityService() {

    private var clipboardManager: ClipboardManager? = null
    private var isListenerRegistered = false

    private val primaryClipListener = ClipboardManager.OnPrimaryClipChangedListener {
        if (!BSyncPreferences.isSyncEnabled(this)) return@OnPrimaryClipChangedListener
        if (!BSyncPreferences.isClipboardSyncEnabled(this)) return@OnPrimaryClipChangedListener
        if (!BSyncForegroundService.isBluetoothAvailable(this)) return@OnPrimaryClipChangedListener

        val clip = clipboardManager?.primaryClip ?: return@OnPrimaryClipChangedListener
        if (clip.itemCount == 0) return@OnPrimaryClipChangedListener
        val text = clip.getItemAt(0).coerceToText(this)?.toString() ?: return@OnPrimaryClipChangedListener
        if (text.isEmpty()) return@OnPrimaryClipChangedListener

        BSyncForegroundService.sendClipboardText(applicationContext, text, force = false)
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        val manager = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        clipboardManager = manager
        if (!isListenerRegistered) {
            manager.addPrimaryClipChangedListener(primaryClipListener)
            isListenerRegistered = true
        }
        if (BSyncPreferences.isSyncEnabled(this)) {
            BSyncForegroundService.startIfPermitted(applicationContext)
        }
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // Minimal no-op: service only keeps background clipboard change listening active.
    }

    override fun onInterrupt() {
        // No-op
    }

    override fun onUnbind(intent: Intent?): Boolean {
        unregisterClipboardListener()
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        unregisterClipboardListener()
        super.onDestroy()
    }

    private fun unregisterClipboardListener() {
        if (!isListenerRegistered) return
        runCatching { clipboardManager?.removePrimaryClipChangedListener(primaryClipListener) }
        isListenerRegistered = false
    }
}
