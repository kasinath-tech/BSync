import Foundation
import ServiceManagement

@MainActor
final class LoginItemManager: ObservableObject {
    @Published private(set) var isEnabled: Bool = false
    @Published private(set) var requiresApproval: Bool = false
    @Published private(set) var statusMessage: String?

    private static let initialRegistrationKey = "com.kasinath.bsync.didAttemptInitialLoginRegistration"

    init() {
        refreshStatus()
    }

    func registerOnFirstLaunchIfNeeded() {
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: Self.initialRegistrationKey) {
            defaults.set(true, forKey: Self.initialRegistrationKey)
            if SMAppService.mainApp.status == .notRegistered {
                do {
                    try SMAppService.mainApp.register()
                } catch {
                    statusMessage = "Install BSync.app in Applications to enable Launch at Login."
                }
            }
        }
        refreshStatus()
    }

    func setEnabled(_ enabled: Bool) {
        statusMessage = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            statusMessage = error.localizedDescription
        }
        refreshStatus()
    }

    func refreshStatus() {
        let status = SMAppService.mainApp.status
        switch status {
        case .enabled:
            isEnabled = true
            requiresApproval = false
            statusMessage = nil
        case .requiresApproval:
            isEnabled = true
            requiresApproval = true
            statusMessage = "Allow BSync in System Settings → Login Items."
        case .notRegistered, .notFound:
            isEnabled = false
            requiresApproval = false
        @unknown default:
            isEnabled = false
            requiresApproval = false
        }
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
