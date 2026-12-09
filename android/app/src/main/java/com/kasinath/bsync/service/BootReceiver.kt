package com.kasinath.bsync.service

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.kasinath.bsync.data.BSyncPreferences

class BootReceiver : BroadcastReceiver() {

    companion object {
        private const val ACTION_QUICKBOOT_POWERON = "android.intent.action.QUICKBOOT_POWERON"
        private const val ACTION_HTC_QUICKBOOT_POWERON = "com.htc.intent.action.QUICKBOOT_POWERON"
    }

    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        val isBootAction = action == Intent.ACTION_BOOT_COMPLETED ||
            action == ACTION_QUICKBOOT_POWERON ||
            action == ACTION_HTC_QUICKBOOT_POWERON ||
            action == Intent.ACTION_MY_PACKAGE_REPLACED

        if (!isBootAction) return
        if (!BSyncPreferences.isSyncEnabled(context)) return

        // If Bluetooth is already initialized and ON, start the foreground service immediately.
        // If Bluetooth is still initializing after boot, BluetoothStateReceiver will start
        // the service as soon as BluetoothAdapter.ACTION_STATE_CHANGED reports STATE_ON.
        if (BSyncForegroundService.isBluetoothEnabled(context)) {
            BSyncForegroundService.startIfPermitted(context)
        } else {
            BSyncForegroundService.markBluetoothOff()
        }
    }
}
