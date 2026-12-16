package com.kasinath.bsync.ble

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothGattServerCallback
import android.bluetooth.BluetoothGattService
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.BluetoothLeAdvertiser
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelUuid
import androidx.core.content.ContextCompat
import com.kasinath.bsync.data.BSyncPreferences
import com.kasinath.bsync.protocol.BSyncBatteryPayload
import com.kasinath.bsync.protocol.BSyncClipboardPayload
import com.kasinath.bsync.protocol.BSyncCommandParser
import com.kasinath.bsync.protocol.BSyncPayload
import com.kasinath.bsync.protocol.BSyncProtocol
import com.kasinath.bsync.protocol.BlePacketChunker
import com.kasinath.bsync.protocol.BlePacketReassembler
import com.kasinath.bsync.protocol.IncomingCommand
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue

class BSyncBleGattServer(private val context: Context) {

    private data class QueuedChunk(
        val device: BluetoothDevice,
        val data: ByteArray
    )

    private val bluetoothManager =
        context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
    private val bluetoothAdapter: BluetoothAdapter?
        get() = bluetoothManager?.adapter

    private val chunker = BlePacketChunker()
    private val incomingCommandReassembler = BlePacketReassembler()
    private val mainHandler = Handler(Looper.getMainLooper())

    private val subscribedDevices = ConcurrentHashMap<String, BluetoothDevice>()
    private val deviceMtus = ConcurrentHashMap<String, Int>()
    private val sendQueue = ConcurrentLinkedQueue<QueuedChunk>()

    @Volatile
    private var inFlightChunk: QueuedChunk? = null

    @Volatile
    private var isStarted = false

    @Volatile
    private var isAdvertising = false

    @Volatile
    private var isServiceAdded = false

    private var gattServer: BluetoothGattServer? = null
    private var eventCharacteristic: BluetoothGattCharacteristic? = null
    private var advertiser: BluetoothLeAdvertiser? = null
    private var receiverRegistered = false

    private val _status = MutableStateFlow(BleStatusSnapshot(BleServerStatus.STOPPED))
    val status: StateFlow<BleStatusSnapshot> = _status.asStateFlow()

    var onDeviceSubscribed: ((BluetoothDevice) -> Unit)? = null
    var onRingCommandReceived: (() -> Unit)? = null
    var onClipboardTextReceived: ((String) -> Unit)? = null
    var onBluetoothStateChanged: ((Boolean) -> Unit)? = null

    private val bluetoothOnStartRunnable = Runnable {
        if (isStarted) {
            startGattAndAdvertising()
        }
    }

    private val chunkTimeoutRunnable = Runnable {
        inFlightChunk = null
        dispatchNextChunk()
    }

    private val bluetoothStateReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != BluetoothAdapter.ACTION_STATE_CHANGED) return
            val state = intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR)
            when (state) {
                BluetoothAdapter.STATE_ON -> {
                    scheduleStartAfterBluetoothOn()
                    onBluetoothStateChanged?.invoke(true)
                }
                BluetoothAdapter.STATE_TURNING_OFF, BluetoothAdapter.STATE_OFF -> {
                    mainHandler.removeCallbacks(bluetoothOnStartRunnable)
                    teardownGattAndAdvertising(restoreAdapterName = false)
                    _status.value = BleStatusSnapshot(BleServerStatus.BLUETOOTH_OFF)
                    onBluetoothStateChanged?.invoke(false)
                }
            }
        }
    }

    private val advertiseCallback = object : AdvertiseCallback() {
        override fun onStartSuccess(settingsInEffect: AdvertiseSettings?) {
            isAdvertising = true
            updateStatusSnapshot()
        }

        override fun onStartFailure(errorCode: Int) {
            isAdvertising = false
            if (errorCode == ADVERTISE_FAILED_DATA_TOO_LARGE) {
                // Retry advertising with primary 128-bit Service UUID only (no scan response).
                startAdvertisingInternal(includeScanResponseName = false)
            } else {
                updateStatusSnapshot()
            }
        }
    }

    private val gattServerCallback = object : BluetoothGattServerCallback() {
        override fun onServiceAdded(status: Int, service: BluetoothGattService) {
            if (service.uuid != BSyncProtocol.SERVICE_UUID) return
            mainHandler.post {
                if (!isStarted || gattServer == null) return@post
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    isServiceAdded = true
                    startAdvertisingInternal(includeScanResponseName = true)
                    updateStatusSnapshot()
                } else {
                    isServiceAdded = false
                }
            }
        }

        override fun onConnectionStateChange(device: BluetoothDevice, status: Int, newState: Int) {
            if (newState == BluetoothProfile.STATE_CONNECTED) {
                deviceMtus.putIfAbsent(device.address, BSyncProtocol.DEFAULT_MTU)
            } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                subscribedDevices.remove(device.address)
                deviceMtus.remove(device.address)
                purgeQueuedChunksForDevice(device.address)
                if (subscribedDevices.isEmpty()) {
                    incomingCommandReassembler.reset()
                }
                updateStatusSnapshot()
            }
        }

        override fun onMtuChanged(device: BluetoothDevice, mtu: Int) {
            val clamped = mtu.coerceIn(BSyncProtocol.DEFAULT_MTU, BSyncProtocol.MAX_MTU)
            deviceMtus[device.address] = clamped
            updateStatusSnapshot()
        }

        @SuppressLint("MissingPermission")
        override fun onCharacteristicReadRequest(
            device: BluetoothDevice,
            requestId: Int,
            offset: Int,
            characteristic: BluetoothGattCharacteristic
        ) {
            if (!hasConnectPermission()) return
            if (device.bondState != BluetoothDevice.BOND_BONDED) {
                ensureOsBonding(device)
                gattServer?.sendResponse(
                    device,
                    requestId,
                    BluetoothGatt.GATT_INSUFFICIENT_AUTHENTICATION,
                    0,
                    null
                )
                return
            }
            if (characteristic.uuid != BSyncProtocol.EVENT_CHARACTERISTIC_UUID) {
                gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_FAILURE, 0, null)
                return
            }
            gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, ByteArray(0))
        }

        @SuppressLint("MissingPermission")
        override fun onDescriptorReadRequest(
            device: BluetoothDevice,
            requestId: Int,
            offset: Int,
            descriptor: BluetoothGattDescriptor
        ) {
            if (!hasConnectPermission()) return
            if (device.bondState != BluetoothDevice.BOND_BONDED) {
                ensureOsBonding(device)
                gattServer?.sendResponse(
                    device,
                    requestId,
                    BluetoothGatt.GATT_INSUFFICIENT_AUTHENTICATION,
                    0,
                    null
                )
                return
            }
            if (descriptor.uuid != BSyncProtocol.CCCD_UUID) {
                gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_FAILURE, 0, null)
                return
            }
            val value = if (subscribedDevices.containsKey(device.address)) {
                BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
            } else {
                BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE
            }
            gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, value)
        }

        @SuppressLint("MissingPermission")
        override fun onDescriptorWriteRequest(
            device: BluetoothDevice,
            requestId: Int,
            descriptor: BluetoothGattDescriptor,
            preparedWrite: Boolean,
            responseNeeded: Boolean,
            offset: Int,
            value: ByteArray
        ) {
            if (!hasConnectPermission()) return
            if (device.bondState != BluetoothDevice.BOND_BONDED) {
                ensureOsBonding(device)
                if (responseNeeded) {
                    gattServer?.sendResponse(
                        device,
                        requestId,
                        BluetoothGatt.GATT_INSUFFICIENT_AUTHENTICATION,
                        0,
                        null
                    )
                }
                return
            }
            if (descriptor.uuid != BSyncProtocol.CCCD_UUID) {
                if (responseNeeded) {
                    gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_FAILURE, 0, null)
                }
                return
            }

            var justSubscribed = false
            when {
                value.contentEquals(BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE) -> {
                    subscribedDevices[device.address] = device
                    deviceMtus.putIfAbsent(device.address, BSyncProtocol.DEFAULT_MTU)
                    updateStatusSnapshot()
                    justSubscribed = true
                }
                value.contentEquals(BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE) -> {
                    subscribedDevices.remove(device.address)
                    purgeQueuedChunksForDevice(device.address)
                    updateStatusSnapshot()
                }
            }

            if (responseNeeded) {
                gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, null)
            }
            if (justSubscribed) {
                mainHandler.postDelayed({
                    if (subscribedDevices.containsKey(device.address)) {
                        onDeviceSubscribed?.invoke(device)
                    }
                }, 150L)
            }
        }

        @SuppressLint("MissingPermission")
        override fun onCharacteristicWriteRequest(
            device: BluetoothDevice,
            requestId: Int,
            characteristic: BluetoothGattCharacteristic,
            preparedWrite: Boolean,
            responseNeeded: Boolean,
            offset: Int,
            value: ByteArray
        ) {
            if (!hasConnectPermission()) return
            if (device.bondState != BluetoothDevice.BOND_BONDED) {
                ensureOsBonding(device)
                if (responseNeeded) {
                    gattServer?.sendResponse(
                        device,
                        requestId,
                        BluetoothGatt.GATT_INSUFFICIENT_AUTHENTICATION,
                        0,
                        null
                    )
                }
                return
            }
            if (characteristic.uuid != BSyncProtocol.COMMAND_CHARACTERISTIC_UUID) {
                if (responseNeeded) {
                    gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_FAILURE, 0, null)
                }
                return
            }
            if (preparedWrite || offset != 0) {
                if (responseNeeded) {
                    gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_INVALID_OFFSET, 0, null)
                }
                return
            }

            if (value.isEmpty()) {
                if (responseNeeded) {
                    gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_FAILURE, 0, null)
                }
                return
            }

            val completeBytes: ByteArray? = if (value[0] == BSyncProtocol.PROTOCOL_VERSION) {
                val reassembled = incomingCommandReassembler.ingest(value)
                if (reassembled == null) {
                    if (responseNeeded) {
                        gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, null)
                    }
                    return
                }
                reassembled
            } else {
                value
            }

            when (val incoming = BSyncCommandParser.parseIncoming(completeBytes)) {
                IncomingCommand.Ring -> {
                    if (responseNeeded) {
                        gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, null)
                    }
                    mainHandler.post {
                        onRingCommandReceived?.invoke()
                    }
                }
                is IncomingCommand.Clipboard -> {
                    if (responseNeeded) {
                        gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, null)
                    }
                    mainHandler.post {
                        onClipboardTextReceived?.invoke(incoming.text)
                    }
                }
                null -> {
                    if (responseNeeded) {
                        gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_FAILURE, 0, null)
                    }
                }
            }
        }

        override fun onNotificationSent(device: BluetoothDevice, status: Int) {
            mainHandler.removeCallbacks(chunkTimeoutRunnable)
            inFlightChunk = null
            dispatchNextChunk()
        }
    }

    fun start() {
        if (isStarted) {
            refreshState()
            return
        }
        isStarted = true
        registerBluetoothReceiverIfNeeded()
        startGattAndAdvertising()
    }

    fun stop() {
        isStarted = false
        unregisterBluetoothReceiverIfNeeded()
        teardownGattAndAdvertising(restoreAdapterName = true)
        _status.value = BleStatusSnapshot(BleServerStatus.STOPPED)
    }

    fun pauseForBluetoothOff() {
        teardownGattAndAdvertising(restoreAdapterName = false)
        _status.value = BleStatusSnapshot(BleServerStatus.BLUETOOTH_OFF)
    }

    fun resumeForBluetoothOn() {
        if (isStarted) {
            scheduleStartAfterBluetoothOn()
        }
    }

    private fun scheduleStartAfterBluetoothOn() {
        mainHandler.removeCallbacks(bluetoothOnStartRunnable)
        if (isStarted && gattServer == null) {
            mainHandler.postDelayed(bluetoothOnStartRunnable, 500L)
        } else if (isStarted) {
            refreshState()
        }
    }

    fun refreshState() {
        if (!isStarted) {
            _status.value = BleStatusSnapshot(BleServerStatus.STOPPED)
            return
        }
        val adapter = bluetoothAdapter
        if (adapter == null || !adapter.isEnabled) {
            _status.value = BleStatusSnapshot(BleServerStatus.BLUETOOTH_OFF)
            return
        }
        if (gattServer == null || !isAdvertising) {
            startGattAndAdvertising()
        } else {
            updateStatusSnapshot()
        }
    }

    @SuppressLint("MissingPermission")
    private fun ensureOsBonding(device: BluetoothDevice) {
        if (!hasConnectPermission()) return
        if (device.bondState == BluetoothDevice.BOND_NONE) {
            runCatching { device.createBond() }
        }
    }

    @SuppressLint("MissingPermission")
    fun enqueuePayload(payload: BSyncPayload) {
        enqueueJsonBytes(payload.toJsonBytes())
    }

    @SuppressLint("MissingPermission")
    fun enqueueBatteryStatus(payload: BSyncBatteryPayload, targetDevice: BluetoothDevice? = null) {
        enqueueJsonBytes(payload.toJsonBytes(), targetDevice)
    }

    @SuppressLint("MissingPermission")
    fun enqueueClipboardText(text: String) {
        enqueueJsonBytes(BSyncClipboardPayload(text).toJsonBytes())
    }

    @SuppressLint("MissingPermission")
    private fun enqueueJsonBytes(jsonBytes: ByteArray, targetDevice: BluetoothDevice? = null) {
        if (!isStarted || subscribedDevices.isEmpty() || !hasConnectPermission()) return
        val targets = if (targetDevice != null) {
            subscribedDevices[targetDevice.address]?.let { mapOf(targetDevice.address to it) } ?: emptyMap()
        } else {
            subscribedDevices
        }
        for ((address, device) in targets) {
            if (device.bondState != BluetoothDevice.BOND_BONDED) continue
            val mtu = deviceMtus[address] ?: BSyncProtocol.DEFAULT_MTU
            val chunks = chunker.chunk(jsonBytes, mtu)
            for (chunk in chunks) {
                if (sendQueue.size < 512) {
                    sendQueue.add(QueuedChunk(device, chunk))
                }
            }
        }
        dispatchNextChunk()
    }

    @SuppressLint("MissingPermission")
    private fun startGattAndAdvertising() {
        val adapter = bluetoothAdapter
        if (adapter == null || !adapter.isEnabled) {
            _status.value = BleStatusSnapshot(BleServerStatus.BLUETOOTH_OFF)
            return
        }
        if (!hasConnectPermission() || !hasAdvertisePermission()) {
            _status.value = BleStatusSnapshot(BleServerStatus.STOPPED)
            return
        }

        applyBSyncAdapterNameIfNeeded(adapter)

        if (gattServer == null) {
            isServiceAdded = false
            val server = bluetoothManager?.openGattServer(context, gattServerCallback)
            if (server == null) {
                _status.value = BleStatusSnapshot(BleServerStatus.BLUETOOTH_OFF)
                return
            }
            val characteristic = BluetoothGattCharacteristic(
                BSyncProtocol.EVENT_CHARACTERISTIC_UUID,
                BluetoothGattCharacteristic.PROPERTY_NOTIFY or
                    BluetoothGattCharacteristic.PROPERTY_READ,
                BluetoothGattCharacteristic.PERMISSION_READ_ENCRYPTED_MITM or
                    BluetoothGattCharacteristic.PERMISSION_WRITE_ENCRYPTED_MITM
            )
            val cccd = BluetoothGattDescriptor(
                BSyncProtocol.CCCD_UUID,
                BluetoothGattDescriptor.PERMISSION_READ_ENCRYPTED_MITM or
                    BluetoothGattDescriptor.PERMISSION_WRITE_ENCRYPTED_MITM
            )
            characteristic.addDescriptor(cccd)

            val commandCharacteristic = BluetoothGattCharacteristic(
                BSyncProtocol.COMMAND_CHARACTERISTIC_UUID,
                BluetoothGattCharacteristic.PROPERTY_WRITE,
                BluetoothGattCharacteristic.PERMISSION_WRITE_ENCRYPTED_MITM
            )

            val service = BluetoothGattService(
                BSyncProtocol.SERVICE_UUID,
                BluetoothGattService.SERVICE_TYPE_PRIMARY
            )
            service.addCharacteristic(characteristic)
            service.addCharacteristic(commandCharacteristic)

            gattServer = server
            eventCharacteristic = characteristic

            val added = runCatching { server.addService(service) }.getOrDefault(false)
            if (!added) {
                runCatching { server.clearServices() }
                runCatching { server.close() }
                gattServer = null
                eventCharacteristic = null
                isServiceAdded = false
            }
            updateStatusSnapshot()
            return
        }

        if (isServiceAdded && !isAdvertising) {
            startAdvertisingInternal(includeScanResponseName = true)
        }
        updateStatusSnapshot()
    }

    @SuppressLint("MissingPermission")
    private fun startAdvertisingInternal(includeScanResponseName: Boolean) {
        val adapter = bluetoothAdapter ?: return
        if (!adapter.isEnabled || !hasAdvertisePermission()) return

        val leAdvertiser = adapter.bluetoothLeAdvertiser ?: return
        advertiser = leAdvertiser
        runCatching { leAdvertiser.stopAdvertising(advertiseCallback) }

        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM)
            .setConnectable(true)
            .setTimeout(0)
            .build()

        val advertiseData = AdvertiseData.Builder()
            .setIncludeDeviceName(false)
            .setIncludeTxPowerLevel(false)
            .addServiceUuid(ParcelUuid(BSyncProtocol.SERVICE_UUID))
            .build()

        val scanResponse = if (includeScanResponseName) {
            AdvertiseData.Builder()
                .setIncludeDeviceName(true)
                .build()
        } else {
            null
        }

        if (scanResponse != null) {
            leAdvertiser.startAdvertising(settings, advertiseData, scanResponse, advertiseCallback)
        } else {
            leAdvertiser.startAdvertising(settings, advertiseData, advertiseCallback)
        }
    }

    @SuppressLint("MissingPermission")
    private fun teardownGattAndAdvertising(restoreAdapterName: Boolean) {
        mainHandler.removeCallbacks(bluetoothOnStartRunnable)
        mainHandler.removeCallbacks(chunkTimeoutRunnable)
        inFlightChunk = null
        sendQueue.clear()
        subscribedDevices.clear()
        deviceMtus.clear()
        incomingCommandReassembler.reset()
        isAdvertising = false
        isServiceAdded = false

        if (hasAdvertisePermission()) {
            runCatching { advertiser?.stopAdvertising(advertiseCallback) }
        }
        advertiser = null

        if (hasConnectPermission()) {
            runCatching { gattServer?.clearServices() }
            runCatching { gattServer?.close() }
            if (restoreAdapterName) {
                restoreOriginalAdapterName()
            }
        }
        gattServer = null
        eventCharacteristic = null
    }

    @SuppressLint("MissingPermission")
    private fun dispatchNextChunk() {
        mainHandler.post {
            if (inFlightChunk != null) return@post
            val next = sendQueue.poll() ?: return@post
            val server = gattServer ?: return@post
            val char = eventCharacteristic ?: return@post
            if (!hasConnectPermission() || !subscribedDevices.containsKey(next.device.address)) {
                dispatchNextChunk()
                return@post
            }

            inFlightChunk = next
            mainHandler.postDelayed(chunkTimeoutRunnable, 2000L)

            val initiated = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                server.notifyCharacteristicChanged(
                    next.device,
                    char,
                    false,
                    next.data
                ) == BluetoothGatt.GATT_SUCCESS
            } else {
                @Suppress("DEPRECATION")
                char.value = next.data
                @Suppress("DEPRECATION")
                server.notifyCharacteristicChanged(next.device, char, false)
            }

            if (!initiated) {
                mainHandler.removeCallbacks(chunkTimeoutRunnable)
                inFlightChunk = null
                dispatchNextChunk()
            }
        }
    }

    private fun purgeQueuedChunksForDevice(address: String) {
        sendQueue.removeAll { it.device.address == address }
        if (inFlightChunk?.device?.address == address) {
            mainHandler.removeCallbacks(chunkTimeoutRunnable)
            inFlightChunk = null
        }
    }

    @SuppressLint("MissingPermission")
    private fun applyBSyncAdapterNameIfNeeded(adapter: BluetoothAdapter) {
        if (!hasConnectPermission()) return
        runCatching {
            val currentName = adapter.name
            if (!currentName.isNullOrEmpty() && currentName != BSyncProtocol.ADVERTISED_LOCAL_NAME) {
                if (BSyncPreferences.getOriginalAdapterName(context) == null) {
                    BSyncPreferences.setOriginalAdapterName(context, currentName)
                }
                adapter.name = BSyncProtocol.ADVERTISED_LOCAL_NAME
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun restoreOriginalAdapterName() {
        if (!hasConnectPermission()) return
        val original = BSyncPreferences.getOriginalAdapterName(context) ?: return
        runCatching {
            val adapter = bluetoothAdapter
            if (adapter != null && adapter.isEnabled && adapter.name == BSyncProtocol.ADVERTISED_LOCAL_NAME) {
                adapter.name = original
            }
            BSyncPreferences.setOriginalAdapterName(context, null)
        }
    }

    @SuppressLint("MissingPermission")
    private fun updateStatusSnapshot() {
        val adapter = bluetoothAdapter
        if (adapter == null || !adapter.isEnabled) {
            _status.value = BleStatusSnapshot(BleServerStatus.BLUETOOTH_OFF)
            return
        }
        val firstConnected = subscribedDevices.values.firstOrNull()
        if (firstConnected != null) {
            val deviceName = if (hasConnectPermission()) {
                runCatching { firstConnected.name }.getOrNull() ?: "Mac"
            } else {
                "Mac"
            }
            val mtu = deviceMtus[firstConnected.address] ?: BSyncProtocol.DEFAULT_MTU
            _status.value = BleStatusSnapshot(
                status = BleServerStatus.CONNECTED,
                connectedDeviceName = deviceName,
                negotiatedMtu = mtu
            )
        } else if (isStarted) {
            _status.value = BleStatusSnapshot(BleServerStatus.ADVERTISING)
        } else {
            _status.value = BleStatusSnapshot(BleServerStatus.STOPPED)
        }
    }

    private fun registerBluetoothReceiverIfNeeded() {
        if (receiverRegistered) return
        val filter = IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED)
        ContextCompat.registerReceiver(
            context,
            bluetoothStateReceiver,
            filter,
            ContextCompat.RECEIVER_NOT_EXPORTED
        )
        receiverRegistered = true
    }

    private fun unregisterBluetoothReceiverIfNeeded() {
        if (!receiverRegistered) return
        runCatching { context.unregisterReceiver(bluetoothStateReceiver) }
        receiverRegistered = false
    }

    private fun hasConnectPermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.BLUETOOTH_CONNECT
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.BLUETOOTH
            ) == PackageManager.PERMISSION_GRANTED
        }
    }

    private fun hasAdvertisePermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.BLUETOOTH_ADVERTISE
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.BLUETOOTH_ADMIN
            ) == PackageManager.PERMISSION_GRANTED
        }
    }
}
