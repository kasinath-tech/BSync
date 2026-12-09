import AppKit
import BSyncCore
import CoreBluetooth
import Foundation

@MainActor
final class BSyncBleManager: NSObject, ObservableObject {
    @Published private(set) var status: BleConnectionStatus = .scanning
    @Published private(set) var discoveredDevices: [DiscoveredBSyncDevice] = []
    @Published private(set) var pairedDeviceId: UUID?
    @Published private(set) var pairedDeviceName: String?
    @Published private(set) var lastConnectionError: String?

    var onEventReceived: ((BSyncEvent) -> Void)?

    private static let pairedUUIDDefaultsKey = "com.kasinath.bsync.pairedPeripheralUUID"
    private static let pairedNameDefaultsKey = "com.kasinath.bsync.pairedPeripheralName"

    private let serviceUUID = CBUUID(string: BSyncProtocol.serviceUUIDString)
    private let eventCharUUID = CBUUID(string: BSyncProtocol.eventCharacteristicUUIDString)
    private let reassembler = BlePacketReassembler()

    private var centralManager: CBCentralManager!
    private var peripheralsById: [UUID: CBPeripheral] = [:]
    private var rssiById: [UUID: Int] = [:]
    private var advertisedNamesById: [UUID: String] = [:]
    private var activePeripheral: CBPeripheral?
    private var isEncryptedLinkVerified = false
    private var notifyRetryTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?

    override init() {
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
                self?.attemptScanAndReconnect()
            }
        }
    }

    deinit {
        notifyRetryTask?.cancel()
        reconnectTask?.cancel()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    func connect(to deviceId: UUID) {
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
        notifyRetryTask?.cancel()
        isEncryptedLinkVerified = false
        guard let active = activePeripheral else { return }
        centralManager.cancelPeripheralConnection(active)
        activePeripheral = nil
        reassembler.reset()
        attemptScanAndReconnect()
    }

    func forgetPairedDevice() {
        lastConnectionError = nil
        notifyRetryTask?.cancel()
        isEncryptedLinkVerified = false
        if let active = activePeripheral {
            centralManager.cancelPeripheralConnection(active)
            activePeripheral = nil
        }
        pairedDeviceId = nil
        pairedDeviceName = nil
        UserDefaults.standard.removeObject(forKey: Self.pairedUUIDDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.pairedNameDefaultsKey)
        reassembler.reset()
        refreshDiscoveredList()
        attemptScanAndReconnect()
    }

    func refreshScan() {
        guard centralManager.state == .poweredOn else { return }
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
        guard centralManager.state == .poweredOn else { return }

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

    private func startReconnectLoopIfNeeded() {
        guard reconnectTask == nil else { return }
        reconnectTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard let self, !Task.isCancelled else { break }
                if self.centralManager.state == .poweredOn,
                   self.activePeripheral == nil || self.activePeripheral?.state == .disconnected {
                    self.attemptScanAndReconnect()
                }
            }
        }
    }

    private func connectPeripheral(_ peripheral: CBPeripheral, displayName: String) {
        isEncryptedLinkVerified = false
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
                self.lastConnectionError = nil
                self.attemptScanAndReconnect()
            case .poweredOff:
                central.stopScan()
                self.notifyRetryTask?.cancel()
                self.isEncryptedLinkVerified = false
                self.activePeripheral = nil
                self.peripheralsById.removeAll()
                self.advertisedNamesById.removeAll()
                self.rssiById.removeAll()
                self.discoveredDevices.removeAll()
                self.reassembler.reset()
                self.status = .bluetoothOff
            case .unauthorized:
                self.isEncryptedLinkVerified = false
                self.activePeripheral = nil
                self.reassembler.reset()
                self.status = .unauthorized
            case .unsupported:
                self.isEncryptedLinkVerified = false
                self.activePeripheral = nil
                self.reassembler.reset()
                self.status = .unsupported
            case .resetting, .unknown:
                self.isEncryptedLinkVerified = false
                self.activePeripheral = nil
                self.reassembler.reset()
                self.status = .scanning
            @unknown default:
                self.status = .scanning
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
            self.notifyRetryTask?.cancel()
            self.isEncryptedLinkVerified = false
            self.activePeripheral = nil
            self.reassembler.reset()
            self.lastConnectionError = message
            self.status = .scanning
            self.attemptScanAndReconnect()
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.notifyRetryTask?.cancel()
            self.isEncryptedLinkVerified = false
            self.activePeripheral = nil
            self.reassembler.reset()
            self.status = .scanning
            self.attemptScanAndReconnect()
        }
    }
}

extension BSyncBleManager: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let errMessage = error?.localizedDescription
        let services = peripheral.services
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let errMessage {
                self.lastConnectionError = errMessage
                return
            }
            guard let service = services?.first(where: { $0.uuid == self.serviceUUID }) else {
                self.lastConnectionError = "BSync GATT service not found on peripheral."
                return
            }
            peripheral.discoverCharacteristics([self.eventCharUUID], for: service)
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
                self.lastConnectionError = errMessage
                return
            }
            guard let characteristic = chars?.first(where: { $0.uuid == self.eventCharUUID }) else {
                self.lastConnectionError = "BSync event characteristic not found."
                return
            }
            self.isEncryptedLinkVerified = false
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
                self.isEncryptedLinkVerified = false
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
                self.status = .scanning
                return
            }
            if isNotifying {
                self.notifyRetryTask?.cancel()
                self.isEncryptedLinkVerified = true
                self.lastConnectionError = nil
                let name = self.displayName(for: peripheral)
                self.savePairedDevice(id: peripheral.identifier, name: name)
                self.status = .connected(deviceName: name)
                self.centralManager.stopScan()
                self.refreshDiscoveredList()
            } else {
                self.isEncryptedLinkVerified = false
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
                _ = self.scheduleAuthRetryIfNeeded(
                    peripheral: peripheral,
                    characteristic: characteristic,
                    nsError: nsError
                )
            }
            return
        }
        guard characteristic.isNotifying, let value = characteristic.value else { return }
        // Ingest packet immediately; completed events are forwarded ephemerally with zero persistence.
        guard let event = reassembler.ingest(value) else { return }
        Task { @MainActor [weak self] in
            guard let self, self.isEncryptedLinkVerified else { return }
            self.onEventReceived?(event)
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
                peripheral.discoverServices([self.serviceUUID])
            }
        }
    }
}
