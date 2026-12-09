package com.kasinath.bsync.ble

enum class BleServerStatus {
    BLUETOOTH_OFF,
    ADVERTISING,
    CONNECTED,
    STOPPED
}

data class BleStatusSnapshot(
    val status: BleServerStatus = BleServerStatus.STOPPED,
    val connectedDeviceName: String? = null,
    val negotiatedMtu: Int = 23
)
