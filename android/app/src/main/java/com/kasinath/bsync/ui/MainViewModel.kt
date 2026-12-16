package com.kasinath.bsync.ui

import android.app.Application
import android.bluetooth.BluetoothAdapter
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import androidx.core.content.ContextCompat
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.kasinath.bsync.ble.BleServerStatus
import com.kasinath.bsync.ble.BleStatusSnapshot
import com.kasinath.bsync.data.BSyncPreferences
import com.kasinath.bsync.service.BSyncForegroundService
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class MainUiState(
    val syncEnabled: Boolean = true,
    val clipboardSyncEnabled: Boolean = true,
    val clipboardSendFeedback: String? = null,
    val bleStatus: BleStatusSnapshot = BleStatusSnapshot(BleServerStatus.STOPPED),
    val bluetoothEnabled: Boolean = true,
    val isRinging: Boolean = false,
    val permissions: PermissionChecklistState = PermissionChecklistState()
) {
    val isBluetoothOff: Boolean
        get() = !bluetoothEnabled || bleStatus.status == BleServerStatus.BLUETOOTH_OFF

    val statusBadgeText: String
        get() = when {
            isBluetoothOff -> "Bluetooth Off — Paused"
            !syncEnabled -> "Sync Paused"
            bleStatus.status == BleServerStatus.CONNECTED -> "Connected to Mac"
            bleStatus.status == BleServerStatus.ADVERTISING -> "Advertising over BLE"
            permissions.bluetoothPermissionsGranted -> "Advertising over BLE"
            else -> "Bluetooth Permission Needed"
        }
}

class MainViewModel(application: Application) : AndroidViewModel(application) {

    private val _uiState = MutableStateFlow(MainUiState())
    val uiState: StateFlow<MainUiState> = _uiState.asStateFlow()
    private var feedbackJob: Job? = null

    private val bluetoothStateReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != BluetoothAdapter.ACTION_STATE_CHANGED) return
            val state = intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR)
            when (state) {
                BluetoothAdapter.STATE_ON -> {
                    _uiState.update { it.copy(bluetoothEnabled = true) }
                    refreshAll()
                }
                BluetoothAdapter.STATE_TURNING_OFF,
                BluetoothAdapter.STATE_OFF -> {
                    _uiState.update {
                        it.copy(
                            bluetoothEnabled = false,
                            bleStatus = BleStatusSnapshot(BleServerStatus.BLUETOOTH_OFF)
                        )
                    }
                }
            }
        }
    }

    init {
        ContextCompat.registerReceiver(
            getApplication(),
            bluetoothStateReceiver,
            IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED),
            ContextCompat.RECEIVER_NOT_EXPORTED
        )
        viewModelScope.launch {
            BSyncForegroundService.bleStatus.collect { snapshot ->
                _uiState.update { current ->
                    val btEnabled = BSyncForegroundService.isBluetoothAvailable(getApplication())
                    current.copy(
                        bleStatus = snapshot,
                        bluetoothEnabled = btEnabled
                    )
                }
            }
        }
        viewModelScope.launch {
            BSyncForegroundService.isRinging.collect { ringing ->
                _uiState.update { current ->
                    current.copy(isRinging = ringing)
                }
            }
        }
        refreshAll()
    }

    fun refreshAll() {
        val context = getApplication<Application>()
        val syncEnabled = BSyncPreferences.isSyncEnabled(context)
        val clipboardSyncEnabled = BSyncPreferences.isClipboardSyncEnabled(context)
        val perms = PermissionHelper.inspectPermissions(context)
        val btEnabled = BSyncForegroundService.isBluetoothAvailable(context)

        _uiState.update {
            it.copy(
                syncEnabled = syncEnabled,
                clipboardSyncEnabled = clipboardSyncEnabled,
                bluetoothEnabled = btEnabled,
                permissions = perms
            )
        }

        if (syncEnabled && perms.bluetoothPermissionsGranted) {
            BSyncForegroundService.startIfPermitted(context)
        }
    }

    fun setSyncEnabled(enabled: Boolean) {
        val context = getApplication<Application>()
        BSyncPreferences.setSyncEnabled(context, enabled)
        _uiState.update { it.copy(syncEnabled = enabled) }

        if (enabled) {
            BSyncForegroundService.startIfPermitted(context)
        } else {
            BSyncForegroundService.stop(context)
        }
        refreshAll()
    }

    fun setClipboardSyncEnabled(enabled: Boolean) {
        val context = getApplication<Application>()
        BSyncPreferences.setClipboardSyncEnabled(context, enabled)
        _uiState.update { it.copy(clipboardSyncEnabled = enabled) }
        if (!enabled) {
            BSyncForegroundService.clipboardTracker.reset()
        }
    }

    fun sendClipboardFromFocus(text: String?) {
        if (text.isNullOrEmpty()) return
        val state = _uiState.value
        if (!state.syncEnabled || !state.clipboardSyncEnabled || state.isBluetoothOff) return
        BSyncForegroundService.sendClipboardText(getApplication(), text, force = false)
    }

    fun sendClipboardNow(text: String?) {
        val feedback = when (
            BSyncForegroundService.sendClipboardText(getApplication(), text.orEmpty(), force = true)
        ) {
            BSyncForegroundService.ClipboardSendResult.SENT -> "Sent to Mac"
            BSyncForegroundService.ClipboardSendResult.EMPTY -> "Clipboard empty"
            BSyncForegroundService.ClipboardSendResult.BLUETOOTH_OFF -> "Bluetooth Off"
            BSyncForegroundService.ClipboardSendResult.NOT_CONNECTED -> "Mac not connected"
            BSyncForegroundService.ClipboardSendResult.SKIPPED_DUPLICATE -> "Already synced"
        }
        _uiState.update { it.copy(clipboardSendFeedback = feedback) }
        feedbackJob?.cancel()
        feedbackJob = viewModelScope.launch {
            delay(2_000L)
            _uiState.update { it.copy(clipboardSendFeedback = null) }
        }
    }

    fun stopRinging() {
        BSyncForegroundService.stopRinging(getApplication())
    }

    override fun onCleared() {
        runCatching {
            getApplication<Application>().unregisterReceiver(bluetoothStateReceiver)
        }
        super.onCleared()
    }
}
