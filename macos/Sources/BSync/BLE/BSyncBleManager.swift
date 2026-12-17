import AppKit
import BSyncCore
import CoreBluetooth
import Foundation

@MainActor
final class BSyncBleManager: NSObject, ObservableObject {
    @Published private(set) var status: BleConnectionStatus = .bluetoothOff {
        didSet {
            statusText = isBluetoothPoweredOn ? status.label : BleConnectionStatus.bluetoothOff.label
        }
    }
    @Published private(set) var statusText: String = BleConnectionStatus.bluetoothOff.label
    @Published private(set) var isBluetoothPoweredOn: Bool = false
    @Published private(set) var isConnected: Bool = false
    @Published private(set) var discoveredDevices: [DiscoveredBSyncDevice] = []
    @Published private(set) var pairedDeviceId: UUID?
    @Published private(set) var pairedDeviceName: String?
    @Published private(set) var lastConnectionError: String?
    @Published private(set) var phoneBatteryLevel: Int?
    @Published private(set) var isPhoneCharging: Bool = false
    @Published private(set) var isRingingFeedback: Bool = false
    @Published private(set) var isClipboardSyncEnabled: Bool
    @Published private(set) var isAutoClearOtpEnabled: Bool

    var onEventReceived: ((BSyncEvent) -> Void)?
    var onBluetoothDisabled: (() -> Void)?

    private static let pairedUUIDDefaultsKey = "com.kasinath.bsync.pairedPeripheralUUID"
    private static let pairedNameDefaultsKey = "com.kasinath.bsync.pairedPeripheralName"
    private static let clipboardSyncDefaultsKey = "clipboardSyncEnabled"
    private static let autoClearOtpDefaultsKey = "autoClearOtpEnabled"

    private nonisolated let serviceUUID = CBUUID(string: BSyncProtocol.serviceUUIDString)
    private nonisolated let eventCharUUID = CBUUID(string: BSyncProtocol.eventCharacteristicUUIDString)
    private nonisolated let commandCharUUID = CBUUID(string: BSyncProtocol.commandCharacteristicUUIDString)
    private let reassembler = BlePacketReassembler()
    private let commandChunker = BlePacketChunker()
    private let clipboardTracker = ClipboardSyncTracker()
    private let jsonEncoder = JSONEncoder()

    private var centralManager: CBCentralManager!
    private var peripheralsById: [UUID: CBPeripheral] = [:]
    private var rssiById: [UUID: Int] = [:]
    private var advertisedNamesById: [UUID: String] = [:]
    private var activePeripheral: CBPeripheral?
    private var commandCharacteristic: CBCharacteristic?
    private var isEncryptedLinkVerified = false
    private var serviceDiscoveryRetryCount = 0
    private var serviceDiscoveryRetryTask: Task<Void, Never>?
    private var healthCheckTask: Task<Void, Never>?
    private var clipboardPollTask: Task<Void, Never>?
    private var clipboardDebounceTask: Task<Void, Never>?
    private var otpClearTask: Task<Void, Never>?
    private var lastPasteboardChangeCount: Int = NSPasteboard.general.changeCount
    private var writeQueue: [Data] = []
    private var isWriteInFlight = false
    private var notifyRetryTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var wakeRecoveryTask: Task<Void, Never>?
    private var wakeProbeTask: Task<Void, Never>?
    private var ringingFeedbackTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?

    override init() {
        self.isClipboardSyncEnabled = UserDefaults.standard.object(forKey: Self.clipboardSyncDefaultsKey) as? Bool ?? true
        self.isAutoClearOtpEnabled = UserDefaults.standard.object(forKey: Self.autoClearOtpDefaultsKey) as? Bool ?? true
        super.init()

        if let savedUUID = UserDefaults.standard.string(forKey: Self.pairedUUIDDefaultsKey),
           let uuid = UUID(uuidString: savedUUID) {
            self.pairedDeviceId = uuid
            self.pairedDeviceName = UserDefaults.standard.string(forKey: Self.pairedNameDefaultsKey)
        }

        self.centralManager = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: true]
        )

        self.wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSystemWake()
            }
        }
    }

    deinit {
        serviceDiscoveryRetryTask?.cancel()
        healthCheckTask?.cancel()
        clipboardPollTask?.cancel()
        clipboardDebounceTask?.cancel()
        otpClearTask?.cancel()
        notifyRetryTask?.cancel()
        reconnectTask?.cancel()
        wakeRecoveryTask?.cancel()
        wakeProbeTask?.cancel()
        ringingFeedbackTask?.cancel()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    func connect(to deviceId: UUID) {
        guard isBluetoothPoweredOn, centralManager.state == .poweredOn else { return }
        lastConnectionError = nil
        notifyRetryTask?.cancel()
        let name = advertisedNamesById[deviceId] ?? peripheralsById[deviceId]?.name ?? BSyncProtocol.advertisedLocalName
        savePairedDevice(id: deviceId, name: name)
        refreshDiscoveredList()

        if let active = activePeripheral, active.identifier != deviceId {
            centralManager.cancelPeripheralConnection(active)
            activePeripheral = nil
        }

        if let peripheral = resolvePeripheral(for: deviceId) {
            connectPeripheral(peripheral, displayName: name)
        } else {
            attemptScanAndReconnect()
        }
    }

    func disconnectActive() {
        let active = activePeripheral
        resetConnectionState()
        if let active {
            centralManager.cancelPeripheralConnection(active)
        }
        attemptScanAndReconnect()
    }

    func forgetPairedDevice() {
        lastConnectionError = nil
        let active = activePeripheral
        resetConnectionState()
        if let active {
            centralManager.cancelPeripheralConnection(active)
        }
        pairedDeviceId = nil
        pairedDeviceName = nil
        UserDefaults.standard.removeObject(forKey: Self.pairedUUIDDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.pairedNameDefaultsKey)
        refreshDiscoveredList()
        attemptScanAndReconnect()
    }

    func setClipboardSyncEnabled(_ enabled: Bool) {
        isClipboardSyncEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.clipboardSyncDefaultsKey)
        if enabled {
            startClipboardPollingIfNeeded()
        } else {
            stopClipboardPolling()
            clipboardTracker.reset()
        }
    }

    func setAutoClearOtpEnabled(_ enabled: Bool) {
        isAutoClearOtpEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.autoClearOtpDefaultsKey)
        if !enabled {
            otpClearTask?.cancel()
            otpClearTask = nil
        }
    }

    func ringPhone() {
        guard isBluetoothPoweredOn,
              centralManager.state == .poweredOn,
              isConnected,
              isEncryptedLinkVerified,
              let peripheral = activePeripheral,
              peripheral.state == .connected else {
            return
        }
        ringingFeedbackTask?.cancel()
        isRingingFeedback = true
        ringingFeedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled {
                self?.isRingingFeedback = false
            }
        }
        enqueueCommandPayload(Data("{\"command\":\"ring\"}".utf8))
    }

    private func enqueueCommandPayload(_ data: Data) {
        guard isBluetoothPoweredOn,
              centralManager.state == .poweredOn,
              isConnected,
              isEncryptedLinkVerified,
              let peripheral = activePeripheral,
              peripheral.state == .connected,
              commandCharacteristic != nil else {
            return
        }
        let maxAttPayload = min(max(peripheral.maximumWriteValueLength(for: .withoutResponse), 20), 500)
        let packets: [Data] = if data.count <= maxAttPayload {
            [data]
        } else {
            commandChunker.chunk(data, maxAttPayload: maxAttPayload)
        }
        for packet in packets where writeQueue.count < 256 {
            writeQueue.append(packet)
        }
        dispatchNextWrite()
    }

    private func dispatchNextWrite() {
        guard !isWriteInFlight, !writeQueue.isEmpty else { return }
        guard isBluetoothPoweredOn,
              centralManager.state == .poweredOn,
              isConnected,
              isEncryptedLinkVerified,
              let peripheral = activePeripheral,
              peripheral.state == .connected,
              let commandCharacteristic else {
            writeQueue.removeAll()
            return
        }
        let next = writeQueue.removeFirst()
        isWriteInFlight = true
        peripheral.writeValue(next, for: commandCharacteristic, type: .withResponse)
    }

    private func startClipboardPollingIfNeeded() {
        guard isBluetoothPoweredOn,
              centralManager.state == .poweredOn,
              isConnected,
              isEncryptedLinkVerified,
              isClipboardSyncEnabled else {
            stopClipboardPolling()
            return
        }
        guard clipboardPollTask == nil else { return }
        lastPasteboardChangeCount = NSPasteboard.general.changeCount
        clipboardPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { break }
                guard self.isBluetoothPoweredOn,
                      self.centralManager.state == .poweredOn,
                      self.isConnected,
                      self.isEncryptedLinkVerified,
                      self.isClipboardSyncEnabled else {
                    break
                }
                self.pollPasteboardChange()
            }
            self?.clipboardPollTask = nil
        }
    }

    private func stopClipboardPolling() {
        clipboardPollTask?.cancel()
        clipboardPollTask = nil
        clipboardDebounceTask?.cancel()
        clipboardDebounceTask = nil
    }

    private func pollPasteboardChange() {
        let pasteboard = NSPasteboard.general
        let currentCount = pasteboard.changeCount
        guard currentCount != lastPasteboardChangeCount else { return }
        lastPasteboardChangeCount = currentCount

        clipboardDebounceTask?.cancel()
        clipboardDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            guard self.isBluetoothPoweredOn,
                  self.centralManager.state == .poweredOn,
                  self.isConnected,
                  self.isEncryptedLinkVerified,
                  self.isClipboardSyncEnabled else {
                return
            }

            let latestPasteboard = NSPasteboard.general
            self.lastPasteboardChangeCount = latestPasteboard.changeCount
            guard let rawText = latestPasteboard.string(forType: .string), !rawText.isEmpty else { return }
            guard let cappedText = self.clipboardTracker.prepareOutgoing(rawText) else { return }
            let encodedPayload = BSyncClipboardPayload.encoded(for: cappedText)
            guard let payload = try? self.jsonEncoder.encode(encodedPayload) else { return }
            self.enqueueCommandPayload(payload)
        }
    }

    private func scheduleOtpAutoClearIfNeeded(for text: String) {
        otpClearTask?.cancel()
        otpClearTask = nil
        guard isAutoClearOtpEnabled, ClipboardSyncHelper.isOtpCode(text) else {
            return
        }
        let expectedHash = ClipboardSyncHelper.sha256Hex(text)
        otpClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard let self, !Task.isCancelled else { return }
            let pasteboard = NSPasteboard.general
            guard let currentText = pasteboard.string(forType: .string) else { return }
            let currentHash = ClipboardSyncHelper.sha256Hex(ClipboardSyncHelper.capUtf8(currentText))
            guard currentHash == expectedHash else { return }
            pasteboard.clearContents()
            self.lastPasteboardChangeCount = pasteboard.changeCount
            self.clipboardTracker.clearIfMatching(hash: expectedHash)
        }
    }

    private func resetConnectionState(clearPeripheral: Bool = true) {
        serviceDiscoveryRetryTask?.cancel()
        serviceDiscoveryRetryTask = nil
        serviceDiscoveryRetryCount = 0
        healthCheckTask?.cancel()
        healthCheckTask = nil
        wakeProbeTask?.cancel()
        wakeProbeTask = nil
        stopClipboardPolling()
        notifyRetryTask?.cancel()
        notifyRetryTask = nil
        ringingFeedbackTask?.cancel()
        ringingFeedbackTask = nil
        writeQueue.removeAll()
        isWriteInFlight = false
        clipboardTracker.reset()
        isConnected = false
        isEncryptedLinkVerified = false
        phoneBatteryLevel = nil
        isPhoneCharging = false
        isRingingFeedback = false
        reassembler.reset()
        if clearPeripheral {
            activePeripheral = nil
            commandCharacteristic = nil
        }
    }

    func refreshScan() {
        rescan()
    }

    func rescan() {
        guard isBluetoothPoweredOn, centralManager.state == .poweredOn else { return }
        discoveredDevices.removeAll()
        centralManager.stopScan()
        attemptScanAndReconnect()
    }

    private func savePairedDevice(id: UUID, name: String) {
        pairedDeviceId = id
        pairedDeviceName = name
        UserDefaults.standard.set(id.uuidString, forKey: Self.pairedUUIDDefaultsKey)
        UserDefaults.standard.set(name, forKey: Self.pairedNameDefaultsKey)
    }

    private func resolvePeripheral(for id: UUID) -> CBPeripheral? {
        if let cached = peripheralsById[id] {
            return cached
        }
        let retrieved = centralManager.retrievePeripherals(withIdentifiers: [id])
        if let first = retrieved.first {
            peripheralsById[id] = first
            return first
        }
        return nil
    }

    private func attemptScanAndReconnect() {
        guard isBluetoothPoweredOn, centralManager.state == .poweredOn else { return }

        if let active = activePeripheral, active.state == .connected {
            return
        }

        // Check system-connected BLE peripherals advertising the BSync service first.
        let systemConnected = centralManager.retrieveConnectedPeripherals(withServices: [serviceUUID])
        for peripheral in systemConnected {
            peripheralsById[peripheral.identifier] = peripheral
            if peripheral.identifier == pairedDeviceId {
                connectPeripheral(peripheral, displayName: displayName(for: peripheral))
                return
            }
        }

        // Attempt direct reconnection to the paired device if cached by CoreBluetooth.
        if let targetId = pairedDeviceId, let targetPeripheral = resolvePeripheral(for: targetId) {
            if targetPeripheral.state == .disconnected {
                connectPeripheral(targetPeripheral, displayName: displayName(for: targetPeripheral))
            }
        } else {
            status = .scanning
        }

        // Keep scanning for BSync Service UUID so rotating RPAs or out-of-range devices reconnect silently.
        centralManager.scanForPeripherals(
            withServices: [serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
        startReconnectLoopIfNeeded()
    }

    private func handleSystemWake() {
        wakeRecoveryTask?.cancel()
        wakeProbeTask?.cancel()
        wakeProbeTask = nil

        wakeRecoveryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, !Task.isCancelled else { return }
            guard self.isBluetoothPoweredOn, self.centralManager.state == .poweredOn else { return }

            if self.isConnected, let peripheral = self.activePeripheral {
                guard peripheral.state == .connected,
                      let service = peripheral.services?.first(where: { $0.uuid == self.serviceUUID }),
                      let eventChar = service.characteristics?.first(where: { $0.uuid == self.eventCharUUID }),
                      eventChar.isNotifying else {
                    self.handleDeadLinkDetected()
                    return
                }
                self.verifyLinkResponsivenessAfterWake(peripheral: peripheral, characteristic: eventChar)
            } else {
                self.attemptScanAndReconnect()
            }
        }
    }

    private func verifyLinkResponsivenessAfterWake(
        peripheral: CBPeripheral,
        characteristic: CBCharacteristic
    ) {
        wakeProbeTask?.cancel()
        wakeProbeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.0))
            guard let self, !Task.isCancelled else { return }
            self.wakeProbeTask = nil
            self.handleDeadLinkDetected()
        }
        peripheral.readValue(for: characteristic)
    }

    private func startReconnectLoopIfNeeded() {
        guard reconnectTask == nil else { return }
        reconnectTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard let self, !Task.isCancelled else { break }
                if self.isBluetoothPoweredOn,
                   self.centralManager.state == .poweredOn,
                   !self.isConnected,
                   self.activePeripheral == nil || self.activePeripheral?.state == .disconnected {
                    self.attemptScanAndReconnect()
                }
            }
        }
    }

    private func startHealthCheckLoop() {
        healthCheckTask?.cancel()
        healthCheckTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled, self.isConnected else { break }
                guard self.isBluetoothPoweredOn,
                      self.centralManager.state == .poweredOn,
                      let peripheral = self.activePeripheral,
                      peripheral.state == .connected,
                      peripheral.services?.contains(where: { $0.uuid == self.serviceUUID }) == true else {
                    self.handleDeadLinkDetected()
                    break
                }
            }
        }
    }

    private func handleDeadLinkDetected() {
        let stalePeripheral = activePeripheral
        resetConnectionState()
        if let stalePeripheral {
            centralManager.cancelPeripheralConnection(stalePeripheral)
        }
        guard isBluetoothPoweredOn, centralManager.state == .poweredOn else {
            status = .bluetoothOff
            return
        }
        status = .disconnectedScanning
        if let stalePeripheral, stalePeripheral.identifier == pairedDeviceId {
            stalePeripheral.delegate = self
            activePeripheral = stalePeripheral
            centralManager.connect(stalePeripheral, options: nil)
        }
        centralManager.scanForPeripherals(
            withServices: [serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
        startReconnectLoopIfNeeded()
    }

    private func connectPeripheral(_ peripheral: CBPeripheral, displayName: String) {
        resetConnectionState(clearPeripheral: false)
        commandCharacteristic = nil
        activePeripheral = peripheral
        peripheral.delegate = self
        status = .connecting(deviceName: displayName)
        centralManager.connect(peripheral, options: [
            CBConnectPeripheralOptionNotifyOnConnectionKey: false,
            CBConnectPeripheralOptionNotifyOnDisconnectionKey: false,
            CBConnectPeripheralOptionNotifyOnNotificationKey: false
        ])
    }

    private func displayName(for peripheral: CBPeripheral) -> String {
        advertisedNamesById[peripheral.identifier]
            ?? peripheral.name
            ?? pairedDeviceName
            ?? BSyncProtocol.advertisedLocalName
    }

    private func refreshDiscoveredList() {
        let devices = peripheralsById.values.map { peripheral in
            let id = peripheral.identifier
            return DiscoveredBSyncDevice(
                id: id,
                name: displayName(for: peripheral),
                rssi: rssiById[id] ?? -60,
                isPairedTarget: id == pairedDeviceId
            )
        }
        discoveredDevices = devices.sorted { lhs, rhs in
            if lhs.isPairedTarget != rhs.isPairedTarget {
                return lhs.isPairedTarget
            }
            return lhs.rssi > rhs.rssi
        }
    }
}

extension BSyncBleManager: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch state {
            case .poweredOn:
                self.isBluetoothPoweredOn = true
                self.lastConnectionError = nil
                self.attemptScanAndReconnect()
            case .poweredOff, .unauthorized, .unsupported, .resetting, .unknown:
                central.stopScan()
                if let active = self.activePeripheral {
                    central.cancelPeripheralConnection(active)
                }
                self.reconnectTask?.cancel()
                self.reconnectTask = nil
                self.resetConnectionState()
                self.peripheralsById.removeAll()
                self.advertisedNamesById.removeAll()
                self.rssiById.removeAll()
                self.discoveredDevices.removeAll()
                self.isBluetoothPoweredOn = false
                self.onBluetoothDisabled?()
                switch state {
                case .poweredOff:
                    self.status = .bluetoothOff
                case .unauthorized:
                    self.status = .unauthorized
                case .unsupported:
                    self.status = .unsupported
                case .resetting, .unknown:
                    self.status = .bluetoothOff
                default:
                    self.status = .bluetoothOff
                }
                self.statusText = BleConnectionStatus.bluetoothOff.label
            @unknown default:
                central.stopScan()
                if let active = self.activePeripheral {
                    central.cancelPeripheralConnection(active)
                }
                self.reconnectTask?.cancel()
                self.reconnectTask = nil
                self.resetConnectionState()
                self.discoveredDevices.removeAll()
                self.isBluetoothPoweredOn = false
                self.onBluetoothDisabled?()
                self.status = .bluetoothOff
                self.statusText = BleConnectionStatus.bluetoothOff.label
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let rssiInt = RSSI.intValue
        Task { @MainActor [weak self] in
            guard let self else { return }
            let id = peripheral.identifier
            self.peripheralsById[id] = peripheral
            if rssiInt != 127 {
                self.rssiById[id] = rssiInt
            }
            if let localName, !localName.isEmpty {
                self.advertisedNamesById[id] = localName
            } else if let name = peripheral.name, !name.isEmpty {
                self.advertisedNamesById[id] = name
            }
            self.refreshDiscoveredList()

            if id == self.pairedDeviceId,
               self.activePeripheral == nil || self.activePeripheral?.state == .disconnected {
                self.connectPeripheral(peripheral, displayName: self.displayName(for: peripheral))
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.lastConnectionError = nil
            self.isConnected = false
            self.isEncryptedLinkVerified = false
            self.serviceDiscoveryRetryTask?.cancel()
            self.serviceDiscoveryRetryTask = nil
            self.serviceDiscoveryRetryCount = 0
            self.activePeripheral = peripheral
            peripheral.delegate = self
            let name = self.displayName(for: peripheral)
            self.status = .connecting(deviceName: name)
            peripheral.discoverServices([self.serviceUUID])
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        let message = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.resetConnectionState()
            self.lastConnectionError = message
            if self.isBluetoothPoweredOn, central.state == .poweredOn {
                self.status = .disconnectedScanning
                self.attemptScanAndReconnect()
            } else {
                self.status = .bluetoothOff
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.resetConnectionState()
            guard self.isBluetoothPoweredOn, central.state == .poweredOn else {
                self.status = .bluetoothOff
                return
            }
            self.status = .disconnectedScanning
            if peripheral.identifier == self.pairedDeviceId || self.pairedDeviceId == nil {
                peripheral.delegate = self
                self.activePeripheral = peripheral
                central.connect(peripheral, options: nil)
            }
            central.scanForPeripherals(
                withServices: [self.serviceUUID],
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
            )
            self.startReconnectLoopIfNeeded()
        }
    }
}

extension BSyncBleManager: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let errMessage = error?.localizedDescription
        let services = peripheral.services
        Task { @MainActor [weak self, peripheral] in
            guard let self else { return }
            guard self.isBluetoothPoweredOn,
                  self.centralManager.state == .poweredOn,
                  peripheral.state == .connected else {
                return
            }

            if errMessage == nil,
               let service = services?.first(where: { $0.uuid == self.serviceUUID }) {
                self.serviceDiscoveryRetryCount = 0
                self.serviceDiscoveryRetryTask?.cancel()
                self.serviceDiscoveryRetryTask = nil
                peripheral.discoverCharacteristics([self.eventCharUUID, self.commandCharUUID], for: service)
                return
            }

            self.isConnected = false
            self.isEncryptedLinkVerified = false

            if self.serviceDiscoveryRetryCount < 3 {
                self.serviceDiscoveryRetryCount += 1
                self.serviceDiscoveryRetryTask?.cancel()
                self.serviceDiscoveryRetryTask = Task { @MainActor [weak self, weak peripheral = peripheral] in
                    try? await Task.sleep(for: .seconds(1.0))
                    guard let self,
                          !Task.isCancelled,
                          self.isBluetoothPoweredOn,
                          self.centralManager.state == .poweredOn,
                          let peripheral,
                          peripheral.state == .connected else {
                        return
                    }
                    peripheral.discoverServices([self.serviceUUID])
                }
                return
            }

            self.lastConnectionError = errMessage ?? "BSync GATT service not found on peripheral."
            self.resetConnectionState()
            self.centralManager.cancelPeripheralConnection(peripheral)
            self.status = .disconnectedScanning
            self.attemptScanAndReconnect()
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        let errMessage = error?.localizedDescription
        let chars = service.characteristics
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let errMessage {
                self.isConnected = false
                self.lastConnectionError = errMessage
                return
            }
            guard let characteristic = chars?.first(where: { $0.uuid == self.eventCharUUID }) else {
                self.isConnected = false
                self.lastConnectionError = "BSync event characteristic not found."
                return
            }
            self.commandCharacteristic = chars?.first(where: { $0.uuid == self.commandCharUUID })
            self.isConnected = false
            self.isEncryptedLinkVerified = false
            self.phoneBatteryLevel = nil
            self.isPhoneCharging = false
            // Read characteristic first so CoreBluetooth negotiates OS-level encrypted bonding smoothly.
            peripheral.readValue(for: characteristic)
            peripheral.setNotifyValue(true, for: characteristic)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        let isNotifying = characteristic.isNotifying
        let nsError = error as NSError?
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let nsError {
                self.resetConnectionState(clearPeripheral: false)
                if self.scheduleAuthRetryIfNeeded(
                    peripheral: peripheral,
                    characteristic: characteristic,
                    nsError: nsError
                ) {
                    return
                }
                if nsError.domain == CBErrorDomain &&
                    nsError.code == CBError.peerRemovedPairingInformation.rawValue {
                    self.lastConnectionError = "Bluetooth bond was removed on Android. Forget BSync in macOS Bluetooth settings and pair again."
                } else {
                    self.lastConnectionError = nsError.localizedDescription
                }
                self.status = .disconnectedScanning
                return
            }
            if isNotifying {
                self.notifyRetryTask?.cancel()
                self.isEncryptedLinkVerified = true
                self.isConnected = true
                self.lastConnectionError = nil
                let name = self.displayName(for: peripheral)
                self.savePairedDevice(id: peripheral.identifier, name: name)
                self.status = .connected(deviceName: name)
                self.centralManager.stopScan()
                self.refreshDiscoveredList()
                self.startHealthCheckLoop()
                self.startClipboardPollingIfNeeded()
            } else {
                self.resetConnectionState(clearPeripheral: false)
                self.status = .disconnectedScanning
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let nsError = error as NSError? {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasWakeProbe = self.wakeProbeTask != nil
                self.wakeProbeTask?.cancel()
                self.wakeProbeTask = nil
                if !self.scheduleAuthRetryIfNeeded(
                    peripheral: peripheral,
                    characteristic: characteristic,
                    nsError: nsError
                ), wasWakeProbe {
                    self.handleDeadLinkDetected()
                }
            }
            return
        }
        if characteristic.uuid == eventCharUUID {
            Task { @MainActor [weak self] in
                self?.wakeProbeTask?.cancel()
                self?.wakeProbeTask = nil
            }
        }
        guard characteristic.uuid == eventCharUUID,
              characteristic.isNotifying,
              let value = characteristic.value else { return }
        // Ingest packet immediately; completed messages are forwarded ephemerally with zero persistence.
        guard let message = reassembler.ingestMessage(value) else { return }
        Task { @MainActor [weak self] in
            guard let self, self.isEncryptedLinkVerified else { return }
            switch message {
            case .event(let event):
                self.onEventReceived?(event)
            case .battery(let battery):
                self.phoneBatteryLevel = min(max(battery.level, 0), 100)
                self.isPhoneCharging = battery.charging
            case .clipboard(let clipboard):
                guard self.isClipboardSyncEnabled,
                      self.isBluetoothPoweredOn,
                      self.isConnected else {
                    return
                }
                guard let acceptedText = self.clipboardTracker.acceptIncoming(clipboard.text) else {
                    return
                }
                self.clipboardDebounceTask?.cancel()
                self.clipboardDebounceTask = nil
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(acceptedText, forType: .string)
                self.lastPasteboardChangeCount = pasteboard.changeCount
                self.scheduleOtpAutoClearIfNeeded(for: acceptedText)
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        let errMessage = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isWriteInFlight = false
            if let errMessage {
                self.lastConnectionError = errMessage
                self.writeQueue.removeAll()
            } else {
                self.dispatchNextWrite()
            }
        }
    }

    private func scheduleAuthRetryIfNeeded(
        peripheral: CBPeripheral,
        characteristic: CBCharacteristic,
        nsError: NSError
    ) -> Bool {
        guard nsError.domain == CBATTErrorDomain,
              nsError.code == CBATTError.insufficientAuthentication.rawValue ||
                nsError.code == CBATTError.insufficientEncryption.rawValue else {
            return false
        }

        isEncryptedLinkVerified = false
        lastConnectionError = "Completing encrypted Bluetooth pairing... Accept the pairing prompt on both devices."
        notifyRetryTask?.cancel()
        notifyRetryTask = Task { @MainActor [weak self, weak peripheral, weak characteristic] in
            try? await Task.sleep(for: .seconds(1.5))
            guard self != nil,
                  !Task.isCancelled,
                  let peripheral,
                  let characteristic,
                  peripheral.state == .connected else {
                return
            }
            peripheral.setNotifyValue(true, for: characteristic)
        }
        return true
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        let invalidatedIds = invalidatedServices.map { $0.uuid.uuidString }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if invalidatedIds.contains(self.serviceUUID.uuidString) {
                self.resetConnectionState(clearPeripheral: false)
                self.commandCharacteristic = nil
                peripheral.discoverServices([self.serviceUUID])
            }
        }
    }
}
