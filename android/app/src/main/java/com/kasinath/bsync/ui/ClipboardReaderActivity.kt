package com.kasinath.bsync.ui

import android.app.Activity
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import com.kasinath.bsync.data.BSyncPreferences
import com.kasinath.bsync.service.BSyncForegroundService

class ClipboardReaderActivity : Activity() {

    private val mainHandler = Handler(Looper.getMainLooper())
    private var hasHandledFocus = false

    private val safetyTimeoutRunnable = Runnable {
        finishSilently()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window?.addFlags(WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE)
        disableTransitions()
        mainHandler.postDelayed(safetyTimeoutRunnable, SAFETY_TIMEOUT_MS)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus || hasHandledFocus) return
        hasHandledFocus = true
        mainHandler.removeCallbacks(safetyTimeoutRunnable)

        if (BSyncPreferences.isSyncEnabled(this) &&
            BSyncPreferences.isClipboardSyncEnabled(this) &&
            BSyncForegroundService.isBluetoothAvailable(this) &&
            !BSyncForegroundService.isRecentMacClipboardWrite()
        ) {
            val manager = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
            val text = runCatching {
                val clip = manager?.primaryClip
                if (clip != null && clip.itemCount > 0) {
                    clip.getItemAt(0).coerceToText(this)?.toString()
                } else {
                    null
                }
            }.getOrNull()

            if (!text.isNullOrBlank()) {
                BSyncForegroundService.sendClipboardText(applicationContext, text, force = false)
            }
        }

        finishSilently()
    }

    override fun onDestroy() {
        mainHandler.removeCallbacks(safetyTimeoutRunnable)
        super.onDestroy()
    }

    private fun finishSilently() {
        mainHandler.removeCallbacks(safetyTimeoutRunnable)
        if (!isFinishing && !isDestroyed) {
            finish()
        }
        disableTransitions()
    }

    @Suppress("DEPRECATION")
    private fun disableTransitions() {
        overridePendingTransition(0, 0)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            runCatching {
                overrideActivityTransition(OVERRIDE_TRANSITION_OPEN, 0, 0)
                overrideActivityTransition(OVERRIDE_TRANSITION_CLOSE, 0, 0)
            }
        }
    }

    companion object {
        private const val SAFETY_TIMEOUT_MS = 300L
    }
}
