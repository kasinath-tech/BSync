package com.kasinath.bsync.service

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.bluetooth.BluetoothManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.kasinath.bsync.R
import com.kasinath.bsync.ble.BSyncBleGattServer
import com.kasinath.bsync.ble.BleServerStatus
import com.kasinath.bsync.ble.BleStatusSnapshot
import com.kasinath.bsync.data.BSyncPreferences
import com.kasinath.bsync.ui.MainActivity
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

class BSyncForegroundService : Service() {

    companion object {
        private const val CHANNEL_ID = "bsync_active_channel"
        private const val NOTIFICATION_ID = 1001
        private const val ACTION_REFRESH = "com.kasinath.bsync.ACTION_REFRESH"

        private val _bleStatus = MutableStateFlow(BleStatusSnapshot(BleServerStatus.STOPPED))
        val bleStatus: StateFlow<BleStatusSnapshot> = _bleStatus.asStateFlow()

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
                    instance?.bleGattServer?.resumeForBluetoothOn() ?: startIfPermitted(context)
                }
            } else {
                instance?.bleGattServer?.pauseForBluetoothOff()
                _bleStatus.value = BleStatusSnapshot(BleServerStatus.BLUETOOTH_OFF)
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, BSyncForegroundService::class.java))
            val btEnabled = isBluetoothEnabled(context)
            _bleStatus.value = BleStatusSnapshot(
                if (btEnabled) BleServerStatus.STOPPED else BleServerStatus.BLUETOOTH_OFF
            )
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
    private lateinit var bleGattServer: BSyncBleGattServer
    private lateinit var callStateMonitor: CallStateMonitor

    private val eventListener = BSyncEventBus.Listener { payload ->
        bleGattServer.enqueuePayload(payload)
    }

    override fun onCreate() {
        super.onCreate()
        activeInstance = this
        createNotificationChannel()
        startForegroundCompat()

        bleGattServer = BSyncBleGattServer(applicationContext)
        callStateMonitor = CallStateMonitor(applicationContext)

        BSyncEventBus.register(eventListener)

        serviceScope.launch {
            bleGattServer.status.collect { snapshot ->
                _bleStatus.value = snapshot
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!BSyncPreferences.isSyncEnabled(this)) {
            stopSelf()
            return START_NOT_STICKY
        }

        startForegroundCompat()
        bleGattServer.start()
        callStateMonitor.start()
        return START_STICKY
    }

    override fun onDestroy() {
        if (activeInstance === this) {
            activeInstance = null
        }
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

    private fun startForegroundCompat() {
        val notification = buildNotification()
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

    private fun buildNotification(): Notification {
        val launchIntent = Intent(this, MainActivity::class.java)
        val pendingIntent = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_bsync_notification)
            .setContentTitle(getString(R.string.service_notification_title))
            .setContentText(getString(R.string.service_notification_text))
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setOngoing(true)
            .setSilent(true)
            .setContentIntent(pendingIntent)
            .build()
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
