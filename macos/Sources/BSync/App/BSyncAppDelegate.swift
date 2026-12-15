import AppKit
import Carbon
import SwiftUI

@main
@MainActor
final class BSyncAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var bleManager: BSyncBleManager!
    private var loginItemManager: LoginItemManager!
    private var overlayManager: PopupOverlayManager!
    private var statusWindow: NSWindow?

    static func main() {
        let app = NSApplication.shared
        let delegate = BSyncAppDelegate()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        loginItemManager = LoginItemManager()
        loginItemManager.registerOnFirstLaunchIfNeeded()

        bleManager = BSyncBleManager()
        overlayManager = PopupOverlayManager()

        bleManager.onEventReceived = { [weak self] event in
            self?.overlayManager.handle(event)
        }
        bleManager.onBluetoothDisabled = { [weak self] in
            self?.overlayManager.dismissAllNotifications()
            self?.overlayManager.dismissCallPopup()
        }

        if !isLaunchedAsLoginItem() {
            showStatusWindow()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showStatusWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Hide the pairing/status window instead of closing/terminating so BLE stays active.
        sender.orderOut(nil)
        return false
    }

    private func showStatusWindow() {
        loginItemManager.refreshStatus()

        if statusWindow == nil {
            let rootView = StatusPairingView(
                bleManager: bleManager,
                loginItemManager: loginItemManager,
                onShowNotificationsChanged: { [weak self] enabled in
                    self?.overlayManager.setShowNotificationsEnabled(enabled)
                },
                onShowCallsChanged: { [weak self] enabled in
                    self?.overlayManager.setShowCallsEnabled(enabled)
                },
                onQuit: { NSApp.terminate(nil) }
            )
            let hostingController = NSHostingController(rootView: rootView)
            let window = NSWindow(contentViewController: hostingController)
            window.title = "BSync"
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.backgroundColor = .black
            window.isOpaque = true
            window.isReleasedWhenClosed = false
            window.center()
            window.delegate = self
            statusWindow = window
        }

        statusWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func isLaunchedAsLoginItem() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == AEEventID(kAEOpenApplication),
              let propData = event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData)) else {
            return false
        }
        return propData.typeCodeValue == DescType(keyAELaunchedAsLogInItem)
    }
}
