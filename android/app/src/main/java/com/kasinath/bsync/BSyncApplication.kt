package com.kasinath.bsync

import android.app.Application
import android.bluetooth.BluetoothAdapter
import android.content.IntentFilter
import androidx.core.content.ContextCompat
import com.kasinath.bsync.data.BSyncPreferences
import com.kasinath.bsync.service.BSyncForegroundService
import com.kasinath.bsync.service.BluetoothStateReceiver

class BSyncApplication : Application() {
    private val bluetoothStateReceiver = BluetoothStateReceiver()

    override fun onCreate() {
        super.onCreate()

        ContextCompat.registerReceiver(
            this,
            bluetoothStateReceiver,
            IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED),
            ContextCompat.RECEIVER_NOT_EXPORTED
        )

        if (BSyncPreferences.isSyncEnabled(this) && BSyncForegroundService.isBluetoothEnabled(this)) {
            BSyncForegroundService.startIfPermitted(this)
        }
    }
}
