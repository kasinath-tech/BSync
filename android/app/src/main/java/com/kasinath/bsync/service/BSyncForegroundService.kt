package com.kasinath.bsync.service

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.kasinath.bsync.R
import com.kasinath.bsync.ble.BSyncBleGattServer
import com.kasinath.bsync.ble.BleServerStatus
import com.kasinath.bsync.ble.BleStatusSnapshot
import com.kasinath.bsync.data.BSyncPreferences
import com.kasinath.bsync.protocol.BSyncBatteryPayload
import com.kasinath.bsync.protocol.ClipboardSyncHelper
import com.kasinath.bsync.protocol.ClipboardSyncTracker
import com.kasinath.bsync.ui.MainActivity
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

enum class ClipboardSendResult {
    SENT,
    EMPTY,
    BLUETOOTH_OFF,
    NOT_CONNECTED,
    SKIPPED_DUPLICATE
}

class BSyncForegroundService : Service() {

    companion object {
        private const val CHANNEL_ID = "bsync_active_channel"
        private const val NOTIFICATION_ID = 1001
        private const val ACTION_REFRESH = "com.kasinath.bsync.ACTION_REFRESH"
        private const val ACTION_STOP_RINGING = "com.kasinath.bsync.ACTION_STOP_RINGING"
        private const val RING_DURATION_MS = 10_000L
        private const val CLIPBOARD_DEBOUNCE_MS = 250L
        private const val OTP_AUTO_CLEAR_DELAY_MS = 60_000L

        private val _bleStatus = MutableStateFlow(BleStatusSnapshot(BleServerStatus.STOPPED))
        val bleStatus: StateFlow<BleStatusSnapshot> = _bleStatus.asStateFlow()

        private val _isRinging = MutableStateFlow(false)
        val isRinging: StateFlow<Boolean> = _isRinging.asStateFlow()

        val clipboardTracker = ClipboardSyncTracker()

        @Volatile
        private var lastMacClipWriteElapsedMs: Long = 0L

        fun isRecentMacClipboardWrite(): Boolean {
            val last = lastMacClipWriteElapsedMs
            return last > 0L && (SystemClock.elapsedRealtime() - last) <= 400L
        }

        @Volatile
        private var activeInstance: BSyncForegroundService? = null

        fun startIfPermitted(context: Context) {
            if (!BSyncPreferences.isSyncEnabled(context)) return
            if (!hasRequiredBluetoothPermissions(context)) return
            val intent = Intent(context, BSyncForegroundService::class.java).apply {
                action = ACTION_REFRESH
            }
            runCatching {
                ContextCompat.startForegroundService(context, intent)
            }
        }

        fun markBluetoothOff() {
            _bleStatus.value = BleStatusSnapshot(BleServerStatus.BLUETOOTH_OFF)
        }

        fun notifyBluetoothStateChanged(context: Context, isOn: Boolean) {
            val instance = activeInstance
            if (isOn) {
                if (BSyncPreferences.isSyncEnabled(context)) {
                    instance?.resumeForBluetoothOn() ?: startIfPermitted(context)
                }
            } else {
                instance?.suspendForBluetoothOff()
                _bleStatus.value = BleStatusSnapshot(BleServerStatus.BLUETOOTH_OFF)
            }
        }

        fun isBluetoothAvailable(context: Context): Boolean {
            if (activeInstance?.isBluetoothSuspended == true) return false
            return isBluetoothEnabled(context)
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, BSyncForegroundService::class.java))
            val btEnabled = isBluetoothEnabled(context)
            _isRinging.value = false
            _bleStatus.value = BleStatusSnapshot(
                if (btEnabled) BleServerStatus.STOPPED else BleServerStatus.BLUETOOTH_OFF
            )
        }

        fun stopRinging(context: Context) {
            val instance = activeInstance
            if (instance != null) {
                instance.stopRinging()
            } else {
                _isRinging.value = false
            }
        }

        fun sendClipboardText(
            context: Context,
            text: String,
            force: Boolean = false
        ): ClipboardSendResult {
            if (!isBluetoothAvailable(context)) return ClipboardSendResult.BLUETOOTH_OFF
            val instance = activeInstance ?: return ClipboardSendResult.NOT_CONNECTED
            if (instance.bleGattServer.status.value.status != BleServerStatus.CONNECTED) {
                return ClipboardSendResult.NOT_CONNECTED
            }
            if (text.isEmpty()) return ClipboardSendResult.EMPTY
            val capped = clipboardTracker.prepareOutgoing(text, force = force)
                ?: return ClipboardSendResult.SKIPPED_DUPLICATE
            instance.bleGattServer.enqueueClipboardText(capped)
            return ClipboardSendResult.SENT
        }

        fun sendClipboardTextDebounced(context: Context, text: String) {
            if (text.isEmpty()) return
            if (!isBluetoothAvailable(context)) return
            val instance = activeInstance ?: return
            if (instance.bleGattServer.status.value.status != BleServerStatus.CONNECTED) return
            instance.scheduleDebouncedClipboardSend(text)
        }

        fun hasRequiredBluetoothPermissions(context: Context): Boolean {
            return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                ContextCompat.checkSelfPermission(
                    context,
                    Manifest.permission.BLUETOOTH_ADVERTISE
                ) == PackageManager.PERMISSION_GRANTED &&
                    ContextCompat.checkSelfPermission(
                        context,
                        Manifest.permission.BLUETOOTH_CONNECT
                    ) == PackageManager.PERMISSION_GRANTED
            } else {
                ContextCompat.checkSelfPermission(
                    context,
                    Manifest.permission.BLUETOOTH
                ) == PackageManager.PERMISSION_GRANTED &&
                    ContextCompat.checkSelfPermission(
                        context,
                        Manifest.permission.BLUETOOTH_ADMIN
                    ) == PackageManager.PERMISSION_GRANTED
            }
        }

        fun isBluetoothEnabled(context: Context): Boolean {
            val manager = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
            return manager?.adapter?.isEnabled == true
        }
    }

    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val mainHandler = Handler(Looper.getMainLooper())
    private lateinit var bleGattServer: BSyncBleGattServer
    private lateinit var callStateMonitor: CallStateMonitor

    @Volatile
    private var currentBatteryLevel: Int? = null

    @Volatile
    private var currentIsCharging: Boolean = false

    @Volatile
    private var isBluetoothSuspended: Boolean = false
    private var batteryReceiverRegistered = false
    private var clipboardManager: ClipboardManager? = null
    private var isClipboardListenerRegistered = false

    private var ringMediaPlayer: MediaPlayer? = null
    private var activeRingtone: Ringtone? = null
    private val autoStopRingRunnable = Runnable { stopRinging() }

    @Volatile
    private var pendingClipboardText: String? = null
    private val clipboardSendDebounceRunnable = Runnable { flushPendingClipboardSend() }

    @Volatile
    private var pendingOtpHash: String? = null
    @Volatile
    private var pendingOtpClipTimestamp: Long = -1L
    private val otpAutoClearRunnable = Runnable { clearPendingOtpClipboardIfUnchanged() }

    private val primaryClipListener = ClipboardManager.OnPrimaryClipChangedListener {
        if (!BSyncPreferences.isSyncEnabled(this)) return@OnPrimaryClipChangedListener
        if (!BSyncPreferences.isClipboardSyncEnabled(this)) return@OnPrimaryClipChangedListener
        if (!isBluetoothAvailable(this)) return@OnPrimaryClipChangedListener

        val clip = clipboardManager?.primaryClip ?: return@OnPrimaryClipChangedListener
        if (clip.itemCount == 0) return@OnPrimaryClipChangedListener
        val text = clip.getItemAt(0).coerceToText(this)?.toString() ?: return@OnPrimaryClipChangedListener
        if (text.isEmpty()) return@OnPrimaryClipChangedListener

        sendClipboardTextDebounced(applicationContext, text)
    }

    private val batteryReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != Intent.ACTION_BATTERY_CHANGED) return
            handleBatteryIntent(intent)
        }
    }

    private val eventListener = BSyncEventBus.Listener { payload ->
        bleGattServer.enqueuePayload(payload)
    }

    override fun onCreate() {
        super.onCreate()
        activeInstance = this
        isBluetoothSuspended = !isBluetoothEnabled(this)
        createNotificationChannel()
        startForegroundCompat()

        bleGattServer = BSyncBleGattServer(applicationContext).apply {
            onDeviceSubscribed = { device ->
                sendBatteryStatusToDevice(device)
            }
            onRingCommandReceived = {
                startRinging()
            }
            onClipboardTextReceived = { text ->
                handleIncomingClipboard(text)
            }
            onBluetoothStateChanged = { isOn ->
                if (isOn) {
                    resumeForBluetoothOn()
                } else {
                    suspendForBluetoothOff()
                }
            }
        }
        callStateMonitor = CallStateMonitor(applicationContext)

        if (!isBluetoothSuspended) {
            registerBatteryReceiver()
            registerClipboardListenerIfPermitted()
        }
        BSyncEventBus.register(eventListener)

        serviceScope.launch {
            bleGattServer.status.collect { snapshot ->
                _bleStatus.value = snapshot
                if (snapshot.status == BleServerStatus.BLUETOOTH_OFF && !isBluetoothSuspended) {
                    suspendForBluetoothOff()
                }
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP_RINGING) {
            stopRinging()
            if (!BSyncPreferences.isSyncEnabled(this)) {
                stopSelf()
                return START_NOT_STICKY
            }
            return START_STICKY
        }

        if (!BSyncPreferences.isSyncEnabled(this)) {
            stopSelf()
            return START_NOT_STICKY
        }

        startForegroundCompat()
        bleGattServer.start()
        if (isBluetoothEnabled(this)) {
            resumeForBluetoothOn()
        } else {
            suspendForBluetoothOff()
        }
        return START_STICKY
    }

    override fun onDestroy() {
        if (activeInstance === this) {
            activeInstance = null
        }
        stopRinging()
        mainHandler.removeCallbacks(clipboardSendDebounceRunnable)
        pendingClipboardText = null
        mainHandler.removeCallbacks(otpAutoClearRunnable)
        pendingOtpHash = null
        pendingOtpClipTimestamp = -1L
        unregisterClipboardListener()
        unregisterBatteryReceiver()
        BSyncEventBus.unregister(eventListener)
        callStateMonitor.stop()
        bleGattServer.stop()
        serviceScope.cancel()
        _bleStatus.value = BleStatusSnapshot(
            if (isBluetoothEnabled(this)) BleServerStatus.STOPPED else BleServerStatus.BLUETOOTH_OFF
        )
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun registerBatteryReceiver() {
        if (batteryReceiverRegistered) return
        val filter = IntentFilter(Intent.ACTION_BATTERY_CHANGED)
        val stickyIntent = ContextCompat.registerReceiver(
            this,
            batteryReceiver,
            filter,
            ContextCompat.RECEIVER_NOT_EXPORTED
        )
        batteryReceiverRegistered = true
        if (stickyIntent != null) {
            handleBatteryIntent(stickyIntent)
        }
    }

    private fun unregisterBatteryReceiver() {
        if (!batteryReceiverRegistered) return
        runCatching { unregisterReceiver(batteryReceiver) }
        batteryReceiverRegistered = false
    }

    private fun registerClipboardListenerIfPermitted() {
        if (isClipboardListenerRegistered) return
        if (isBluetoothSuspended || !isBluetoothEnabled(this)) return
        val hasReadLogs = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.READ_LOGS
        ) == PackageManager.PERMISSION_GRANTED
        if (!hasReadLogs) return

        val manager = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        clipboardManager = manager
        manager.addPrimaryClipChangedListener(primaryClipListener)
        isClipboardListenerRegistered = true
    }

    private fun unregisterClipboardListener() {
        if (!isClipboardListenerRegistered) return
        runCatching { clipboardManager?.removePrimaryClipChangedListener(primaryClipListener) }
        isClipboardListenerRegistered = false
    }

    private fun handleBatteryIntent(intent: Intent) {
        val rawLevel = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
        if (rawLevel < 0 || scale <= 0) return

        val percentage = ((rawLevel * 100f) / scale).roundToInt().coerceIn(0, 100)
        val status = intent.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
        val charging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
            status == BatteryManager.BATTERY_STATUS_FULL

        val changed = currentBatteryLevel != percentage || currentIsCharging != charging
        currentBatteryLevel = percentage
        currentIsCharging = charging

        if (changed) {
            bleGattServer.enqueueBatteryStatus(BSyncBatteryPayload(percentage, charging))
        }
    }

    private fun sendBatteryStatusToDevice(device: BluetoothDevice) {
        if (currentBatteryLevel == null) {
            val sticky = ContextCompat.registerReceiver(
                this,
                null,
                IntentFilter(Intent.ACTION_BATTERY_CHANGED),
                ContextCompat.RECEIVER_NOT_EXPORTED
            )
            if (sticky != null) {
                handleBatteryIntent(sticky)
            }
        }
        val level = currentBatteryLevel ?: return
        bleGattServer.enqueueBatteryStatus(
            BSyncBatteryPayload(level, currentIsCharging),
            targetDevice = device
        )
    }

    private fun startRinging() {
        mainHandler.post {
            mainHandler.removeCallbacks(autoStopRingRunnable)
            mainHandler.postDelayed(autoStopRingRunnable, RING_DURATION_MS)

            if (_isRinging.value && (ringMediaPlayer != null || activeRingtone != null)) {
                return@post
            }

            stopAlarmPlayersOnly()

            val alarmUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)

            val alarmAttributes = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ALARM)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()

            var started = false
            if (alarmUri != null) {
                started = runCatching {
                    val player = MediaPlayer().apply {
                        setAudioAttributes(alarmAttributes)
                        setDataSource(applicationContext, alarmUri)
                        isLooping = true
                        prepare()
                        start()
                    }
                    ringMediaPlayer = player
                    true
                }.getOrDefault(false)

                if (!started) {
                    runCatching {
                        val ringtone = RingtoneManager.getRingtone(applicationContext, alarmUri)?.apply {
                            audioAttributes = alarmAttributes
                            isLooping = true
                            play()
                        }
                        if (ringtone != null) {
                            activeRingtone = ringtone
                            started = true
                        }
                    }
                }
            }

            if (started) {
                _isRinging.value = true
                updateNotification()
            } else {
                mainHandler.removeCallbacks(autoStopRingRunnable)
            }
        }
    }

    private fun stopRinging() {
        val stopWork = {
            mainHandler.removeCallbacks(autoStopRingRunnable)
            stopAlarmPlayersOnly()
            if (_isRinging.value) {
                _isRinging.value = false
                updateNotification()
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            stopWork()
        } else {
            mainHandler.post(stopWork)
        }
    }

    private fun stopAlarmPlayersOnly() {
        ringMediaPlayer?.let { player ->
            runCatching {
                if (player.isPlaying) {
                    player.stop()
                }
            }
            runCatching { player.release() }
        }
        ringMediaPlayer = null

        activeRingtone?.let { ringtone ->
            runCatching { ringtone.stop() }
        }
        activeRingtone = null
    }

    private fun suspendForBluetoothOff() {
        val work = {
            isBluetoothSuspended = true
            mainHandler.removeCallbacks(clipboardSendDebounceRunnable)
            pendingClipboardText = null
            bleGattServer.pauseForBluetoothOff()
            unregisterClipboardListener()
            unregisterBatteryReceiver()
            stopRinging()
            callStateMonitor.stop()
            _bleStatus.value = BleStatusSnapshot(BleServerStatus.BLUETOOTH_OFF)
            updateNotification()
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            work()
        } else {
            mainHandler.post(work)
        }
    }

    private fun resumeForBluetoothOn() {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            performResumeForBluetoothOn()
        } else {
            mainHandler.post { performResumeForBluetoothOn() }
        }
    }

    private fun performResumeForBluetoothOn() {
        if (!BSyncPreferences.isSyncEnabled(this) || !isBluetoothEnabled(this)) {
            return
        }
        isBluetoothSuspended = false
        bleGattServer.resumeForBluetoothOn()
        registerBatteryReceiver()
        registerClipboardListenerIfPermitted()
        callStateMonitor.start()
        updateNotification()
    }

    private fun scheduleDebouncedClipboardSend(text: String) {
        pendingClipboardText = text
        mainHandler.removeCallbacks(clipboardSendDebounceRunnable)
        mainHandler.postDelayed(clipboardSendDebounceRunnable, CLIPBOARD_DEBOUNCE_MS)
    }

    private fun flushPendingClipboardSend() {
        val text = pendingClipboardText ?: return
        pendingClipboardText = null
        if (!BSyncPreferences.isSyncEnabled(this)) return
        if (!BSyncPreferences.isClipboardSyncEnabled(this)) return
        if (!isBluetoothAvailable(this)) return
        if (bleGattServer.status.value.status != BleServerStatus.CONNECTED) return

        val capped = clipboardTracker.prepareOutgoing(text, force = false) ?: return
        bleGattServer.enqueueClipboardText(capped)
    }

    private fun handleIncomingClipboard(text: String) {
        if (!BSyncPreferences.isSyncEnabled(this)) return
        if (!BSyncPreferences.isClipboardSyncEnabled(this)) return
        if (!isBluetoothAvailable(this)) return

        val accepted = clipboardTracker.acceptIncoming(text) ?: return
        mainHandler.removeCallbacks(clipboardSendDebounceRunnable)
        pendingClipboardText = null

        val clipboardManager = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        lastMacClipWriteElapsedMs = SystemClock.elapsedRealtime()
        runCatching {
            clipboardManager.setPrimaryClip(ClipData.newPlainText("BSync", accepted))
        }
        val writtenTimestamp = runCatching { clipboardManager.primaryClipDescription?.timestamp }
            .getOrNull() ?: -1L
        scheduleOtpAutoClearIfNeeded(accepted, writtenTimestamp)
    }

    private fun scheduleOtpAutoClearIfNeeded(text: String, writtenTimestamp: Long) {
        mainHandler.removeCallbacks(otpAutoClearRunnable)
        pendingOtpHash = null
        pendingOtpClipTimestamp = -1L

        if (!ClipboardSyncHelper.isOtpCode(text)) return
        pendingOtpHash = ClipboardSyncHelper.sha256Hex(text)
        pendingOtpClipTimestamp = writtenTimestamp
        mainHandler.postDelayed(otpAutoClearRunnable, OTP_AUTO_CLEAR_DELAY_MS)
    }

    private fun clearPendingOtpClipboardIfUnchanged() {
        val expectedHash = pendingOtpHash ?: return
        val expectedTimestamp = pendingOtpClipTimestamp
        pendingOtpHash = null
        pendingOtpClipTimestamp = -1L

        val manager = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        val readableClip = runCatching { manager.primaryClip }.getOrNull()
        val matchesCurrent = if (readableClip != null && readableClip.itemCount > 0) {
            val currentText = readableClip.getItemAt(0).coerceToText(this)?.toString().orEmpty()
            val currentHash = ClipboardSyncHelper.sha256Hex(ClipboardSyncHelper.capUtf8(currentText))
            currentHash == expectedHash
        } else {
            val desc = runCatching { manager.primaryClipDescription }.getOrNull()
            desc != null &&
                desc.label == "BSync" &&
                expectedTimestamp > 0L &&
                desc.timestamp == expectedTimestamp &&
                clipboardTracker.matchesLastReceivedHash(expectedHash)
        }

        if (!matchesCurrent) return

        runCatching {
            lastMacClipWriteElapsedMs = SystemClock.elapsedRealtime()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                manager.clearPrimaryClip()
            } else {
                manager.setPrimaryClip(ClipData.newPlainText("", ""))
            }
        }
        clipboardTracker.clearIfMatching(expectedHash)
    }

    private fun updateNotification() {
        val manager = getSystemService(NotificationManager::class.java) ?: return
        manager.notify(
            NOTIFICATION_ID,
            buildNotification(
                isRinging = _isRinging.value,
                isBluetoothOff = isBluetoothSuspended || !isBluetoothEnabled(this)
            )
        )
    }

    private fun startForegroundCompat() {
        val notification = buildNotification(
            isRinging = _isRinging.value,
            isBluetoothOff = isBluetoothSuspended || !isBluetoothEnabled(this)
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun buildNotification(
        isRinging: Boolean = false,
        isBluetoothOff: Boolean = false
    ): Notification {
        val launchIntent = Intent(this, MainActivity::class.java)
        val pendingIntent = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val titleRes = when {
            isRinging -> R.string.ringing_notification_title
            isBluetoothOff -> R.string.bluetooth_off_notification_title
            else -> R.string.service_notification_title
        }
        val textRes = when {
            isRinging -> R.string.ringing_notification_text
            isBluetoothOff -> R.string.bluetooth_off_notification_text
            else -> R.string.service_notification_text
        }

        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_bsync_notification)
            .setContentTitle(getString(titleRes))
            .setContentText(getString(textRes))
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setOngoing(true)
            .setSilent(true)
            .setContentIntent(pendingIntent)

        if (isRinging && !isBluetoothOff) {
            val stopIntent = Intent(this, BSyncForegroundService::class.java).apply {
                action = ACTION_STOP_RINGING
            }
            val stopPendingIntent = PendingIntent.getService(
                this,
                1,
                stopIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            builder.addAction(
                android.R.drawable.ic_lock_silent_mode,
                getString(R.string.action_stop_ringing),
                stopPendingIntent
            )
        }

        return builder.build()
    }

    private fun createNotificationChannel() {
        val manager = getSystemService(NotificationManager::class.java) ?: return
        val channel = NotificationChannel(
            CHANNEL_ID,
            getString(R.string.service_notification_channel_name),
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            setShowBadge(false)
            enableLights(false)
            enableVibration(false)
            setSound(null, null)
        }
        manager.createNotificationChannel(channel)
    }
}
