package com.kasinath.bsync.ui

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.kasinath.bsync.ble.BleServerStatus
import com.kasinath.bsync.ble.BleStatusSnapshot
import com.kasinath.bsync.data.BSyncPreferences
import com.kasinath.bsync.service.BSyncForegroundService
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class MainUiState(
    val syncEnabled: Boolean = true,
    val pairingCode: String = "",
    val bleStatus: BleStatusSnapshot = BleStatusSnapshot(BleServerStatus.STOPPED),
    val bluetoothEnabled: Boolean = true,
    val permissions: PermissionChecklistState = PermissionChecklistState()
) {
    val statusBadgeText: String
        get() = when {
            !bluetoothEnabled || bleStatus.status == BleServerStatus.BLUETOOTH_OFF -> "Bluetooth Off"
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

    init {
        viewModelScope.launch {
            BSyncForegroundService.bleStatus.collect { snapshot ->
                _uiState.update { current ->
                    current.copy(
                        bleStatus = snapshot,
                        bluetoothEnabled = BSyncForegroundService.isBluetoothEnabled(getApplication())
                    )
                }
            }
        }
        refreshAll()
    }

    fun refreshAll() {
        val context = getApplication<Application>()
        val syncEnabled = BSyncPreferences.isSyncEnabled(context)
        val pairingCode = BSyncPreferences.getPairingCode(context)
        val perms = PermissionHelper.inspectPermissions(context)
        val btEnabled = BSyncForegroundService.isBluetoothEnabled(context)

        _uiState.update {
            it.copy(
                syncEnabled = syncEnabled,
                pairingCode = pairingCode,
                bluetoothEnabled = btEnabled,
                permissions = perms
            )
        }

        if (syncEnabled && perms.bluetoothPermissionsGranted) {
            BSyncForegroundService.startIfPermitted(context)
        }
    }

    fun updatePairingCode(rawInput: String) {
        val sanitized = rawInput.filter { it.isDigit() }.take(6)
        val context = getApplication<Application>()
        BSyncPreferences.setPairingCode(context, sanitized)
        _uiState.update { it.copy(pairingCode = sanitized) }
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
}
