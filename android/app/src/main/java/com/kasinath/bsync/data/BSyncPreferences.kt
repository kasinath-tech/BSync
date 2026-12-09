package com.kasinath.bsync.data

import android.content.Context

object BSyncPreferences {
    private const val PREFS_NAME = "bsync_prefs"
    private const val KEY_BSYNC_ENABLED = "bsync_enabled"
    private const val KEY_ORIGINAL_ADAPTER_NAME = "original_adapter_name"
    private const val KEY_PAIRING_CODE = "ble_pairing_code"

    fun isSyncEnabled(context: Context): Boolean {
        return context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getBoolean(KEY_BSYNC_ENABLED, true)
    }

    fun setSyncEnabled(context: Context, enabled: Boolean) {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_BSYNC_ENABLED, enabled)
            .apply()
    }

    fun getOriginalAdapterName(context: Context): String? {
        return context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_ORIGINAL_ADAPTER_NAME, null)
    }

    fun setOriginalAdapterName(context: Context, name: String?) {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .apply {
                if (name == null) {
                    remove(KEY_ORIGINAL_ADAPTER_NAME)
                } else {
                    putString(KEY_ORIGINAL_ADAPTER_NAME, name)
                }
            }
            .apply()
    }

    fun getPairingCode(context: Context): String {
        return context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_PAIRING_CODE, "")
            .orEmpty()
    }

    fun setPairingCode(context: Context, code: String) {
        val sanitized = code.filter { it.isDigit() }.take(6)
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_PAIRING_CODE, sanitized)
            .apply()
    }
}
