package com.kasinath.bsync.service

import android.bluetooth.BluetoothAdapter
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.kasinath.bsync.data.BSyncPreferences

class BluetoothStateReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action != BluetoothAdapter.ACTION_STATE_CHANGED) return
        val state = intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR)

        when (state) {
            BluetoothAdapter.STATE_ON -> {
                if (BSyncPreferences.isSyncEnabled(context)) {
                    BSyncForegroundService.startIfPermitted(context)
                    BSyncForegroundService.notifyBluetoothStateChanged(context, isOn = true)
                }
            }
            BluetoothAdapter.STATE_TURNING_OFF,
            BluetoothAdapter.STATE_OFF -> {
                BSyncForegroundService.notifyBluetoothStateChanged(context, isOn = false)
            }
        }
    }
}
