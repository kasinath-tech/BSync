package com.kasinath.bsync.ui

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import com.kasinath.bsync.service.BSyncForegroundService

class SendToMacActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val sharedText = extractSharedText(intent)
        val message = if (sharedText.isNullOrEmpty()) {
            "No text selected to send"
        } else {
            when (BSyncForegroundService.sendClipboardText(this, sharedText, force = true)) {
                BSyncForegroundService.ClipboardSendResult.SENT -> "Sent to Mac"
                BSyncForegroundService.ClipboardSendResult.BLUETOOTH_OFF -> "Bluetooth is off — paused"
                BSyncForegroundService.ClipboardSendResult.NOT_CONNECTED -> "Mac is not connected"
                BSyncForegroundService.ClipboardSendResult.EMPTY -> "No text selected to send"
                BSyncForegroundService.ClipboardSendResult.SKIPPED_DUPLICATE -> "Already synced"
            }
        }

        Toast.makeText(applicationContext, message, Toast.LENGTH_SHORT).show()
        finish()
    }

    private fun extractSharedText(intent: Intent?): String? {
        if (intent?.action != Intent.ACTION_SEND) return null
        val extraText = intent.getStringExtra(Intent.EXTRA_TEXT)
        if (!extraText.isNullOrEmpty()) return extraText

        val clip = intent.clipData ?: return null
        if (clip.itemCount == 0) return null
        return clip.getItemAt(0).coerceToText(this)?.toString()
    }
}
