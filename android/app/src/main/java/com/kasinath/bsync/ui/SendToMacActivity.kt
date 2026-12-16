package com.kasinath.bsync.ui

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import com.kasinath.bsync.service.BSyncForegroundService
import com.kasinath.bsync.service.ClipboardSendResult

class SendToMacActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val sharedText = extractSharedText(intent)
        val message = if (sharedText.isNullOrEmpty()) {
            "No text selected to send"
        } else {
            when (BSyncForegroundService.sendClipboardText(this, sharedText, force = true)) {
                ClipboardSendResult.SENT -> "Sent to Mac"
                ClipboardSendResult.BLUETOOTH_OFF -> "Bluetooth is off — paused"
                ClipboardSendResult.NOT_CONNECTED -> "Mac is not connected"
                ClipboardSendResult.EMPTY -> "No text selected to send"
                ClipboardSendResult.SKIPPED_DUPLICATE -> "Already synced"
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
