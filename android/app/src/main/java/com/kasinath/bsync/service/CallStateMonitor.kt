package com.kasinath.bsync.service

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.telephony.PhoneStateListener
import android.telephony.TelephonyCallback
import android.telephony.TelephonyManager
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat
import com.kasinath.bsync.data.BSyncPreferences
import com.kasinath.bsync.protocol.BSyncEventType
import com.kasinath.bsync.protocol.BSyncPayload
import java.util.UUID

class CallStateMonitor(private val context: Context) {

    private val telephonyManager =
        context.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager

    @Volatile
    private var isRegistered = false

    private var telephonyCallback: TelephonyCallback? = null

    @Suppress("DEPRECATION")
    private var legacyListener: PhoneStateListener? = null

    @SuppressLint("MissingPermission")
    fun start() {
        if (isRegistered) return
        if (!hasReadPhoneStatePermission()) return
        val tm = telephonyManager ?: return

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val callback = CallTelephonyCallback()
            runCatching {
                tm.registerTelephonyCallback(context.mainExecutor, callback)
                telephonyCallback = callback
                isRegistered = true
            }
        } else {
            @Suppress("DEPRECATION")
            val listener = object : PhoneStateListener() {
                @Deprecated("Deprecated in Java")
                override fun onCallStateChanged(state: Int, phoneNumber: String?) {
                    CallStateCoordinator.onTelephonyStateChanged(
                        context = context,
                        state = state,
                        rawNumber = phoneNumber
                    )
                }
            }
            @Suppress("DEPRECATION")
            runCatching {
                tm.listen(listener, PhoneStateListener.LISTEN_CALL_STATE)
                legacyListener = listener
                isRegistered = true
            }
        }
    }

    fun stop() {
        if (!isRegistered) return
        val tm = telephonyManager
        if (tm != null) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                telephonyCallback?.let { runCatching { tm.unregisterTelephonyCallback(it) } }
                telephonyCallback = null
            } else {
                @Suppress("DEPRECATION")
                legacyListener?.let { runCatching { tm.listen(it, PhoneStateListener.LISTEN_NONE) } }
                legacyListener = null
            }
        }
        isRegistered = false
        CallStateCoordinator.reset()
    }

    private fun hasReadPhoneStatePermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.READ_PHONE_STATE
        ) == PackageManager.PERMISSION_GRANTED
    }

    @RequiresApi(Build.VERSION_CODES.S)
    private inner class CallTelephonyCallback : TelephonyCallback(), TelephonyCallback.CallStateListener {
        override fun onCallStateChanged(state: Int) {
            CallStateCoordinator.onTelephonyStateChanged(
                context = context,
                state = state,
                rawNumber = null
            )
        }
    }
}

/**
 * Coordinates telephony state transitions with incoming call notification metadata
 * so caller name/number is surfaced immediately and dismissed on answer/miss/hangup.
 */
object CallStateCoordinator {
    private var activeCallId: String? = null
    private var isRinging: Boolean = false
    private var cachedCallerName: String? = null
    private var cachedCallerNumber: String? = null
    private var cachedAtMs: Long = 0L

    @Synchronized
    fun onTelephonyStateChanged(context: Context, state: Int, rawNumber: String?) {
        if (!BSyncPreferences.isSyncEnabled(context)) return
        if (!BSyncForegroundService.isBluetoothAvailable(context)) return
        val now = System.currentTimeMillis()

        when (state) {
            TelephonyManager.CALL_STATE_RINGING -> {
                val callId = activeCallId ?: UUID.randomUUID().toString().also { activeCallId = it }
                isRinging = true

                val numberFromTelephony = rawNumber?.trim()?.takeIf { it.isNotEmpty() }
                val freshCache = (now - cachedAtMs) <= 4_000L
                val title = if (freshCache && !cachedCallerName.isNullOrBlank()) {
                    cachedCallerName!!
                } else {
                    "Incoming Call"
                }
                val body = numberFromTelephony
                    ?: if (freshCache && !cachedCallerNumber.isNullOrBlank()) cachedCallerNumber!! else ""

                BSyncEventBus.emit(
                    BSyncPayload(
                        id = callId,
                        type = BSyncEventType.CALL,
                        appName = "Phone",
                        title = title,
                        body = body,
                        timestamp = now
                    )
                )
            }

            TelephonyManager.CALL_STATE_OFFHOOK,
            TelephonyManager.CALL_STATE_IDLE -> {
                if (isRinging) {
                    val endedId = activeCallId ?: UUID.randomUUID().toString()
                    BSyncEventBus.emit(
                        BSyncPayload(
                            id = endedId,
                            type = BSyncEventType.CALL_ENDED,
                            appName = "Phone",
                            title = "Call Ended",
                            body = "",
                            timestamp = now
                        )
                    )
                }
                reset()
            }
        }
    }

    /**
     * Enriches an active ringing call when Android's Dialer posts a CATEGORY_CALL notification
     * containing the resolved contact name or phone number.
     */
    @Synchronized
    fun onIncomingCallNotification(title: String, body: String): Boolean {
        val now = System.currentTimeMillis()
        val cleanTitle = title.trim()
        val cleanBody = body.trim()

        if (cleanTitle.isNotEmpty()) cachedCallerName = cleanTitle
        if (cleanBody.isNotEmpty()) cachedCallerNumber = cleanBody
        cachedAtMs = now

        if (!isRinging || activeCallId == null) {
            return false
        }

        BSyncEventBus.emit(
            BSyncPayload(
                id = activeCallId!!,
                type = BSyncEventType.CALL,
                appName = "Phone",
                title = cleanTitle.ifEmpty { "Incoming Call" },
                body = cleanBody,
                timestamp = now
            )
        )
        return true
    }

    @Synchronized
    fun reset() {
        isRinging = false
        activeCallId = null
        cachedCallerName = null
        cachedCallerNumber = null
        cachedAtMs = 0L
    }
}
