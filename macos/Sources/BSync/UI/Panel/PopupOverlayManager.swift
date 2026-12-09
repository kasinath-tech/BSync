import AppKit
import BSyncCore
import SwiftUI

@MainActor
final class PopupOverlayManager {
    private static let autoDismissSeconds: TimeInterval = 5.0
    private static let minNotificationPanelHeight: CGFloat = 64.0
    private static let maxNotificationPanelHeight: CGFloat = 180.0
    private static let topMargin: CGFloat = 8.0
    private static let rightMargin: CGFloat = 8.0
    private static let showNotificationsKey = "showNotifications"
    private static let showCallsKey = "showCalls"

    private var callPanel: FloatingPanel?
    private var callViewState: DynamicCallViewState?

    private var notificationPanel: FloatingPanel?
    private var notificationHostingView: NSHostingView<NotificationPopupView>?
    private var notificationState: NotificationPopupState?
    private var notificationDismissWorkItem: DispatchWorkItem?

    private var showNotificationsEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.showNotificationsKey) as? Bool ?? true
    }

    private var showCallsEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.showCallsKey) as? Bool ?? true
    }

    func handle(_ event: BSyncEvent) {
        switch event.type {
        case .call:
            guard showCallsEnabled else { return }
            showCallPopup(event)
        case .callEnded:
            dismissCallPopup()
        case .notification:
            guard showNotificationsEnabled else { return }
            showNotificationPopup(event)
        }
    }

    func setShowNotificationsEnabled(_ enabled: Bool) {
        if !enabled {
            dismissAllNotifications()
        }
    }

    func setShowCallsEnabled(_ enabled: Bool) {
        if !enabled {
            dismissCallPopup()
        }
    }

    func dismissAllNotifications() {
        notificationDismissWorkItem?.cancel()
        notificationDismissWorkItem = nil
        notificationState = nil

        if let panel = notificationPanel {
            notificationPanel = nil
            notificationHostingView = nil
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
    }

    func dismissCallPopup() {
        guard let panel = callPanel else { return }
        let viewState = callViewState
        callPanel = nil
        callViewState = nil

        if let viewState {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                viewState.isVisible = false
            }
        }

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak panel] in
            Task { @MainActor in
                panel?.orderOut(nil)
                panel?.contentView = nil
                panel?.close()
            }
        })
    }

    private func showCallPopup(_ event: BSyncEvent) {
        dismissCallPopupImmediate()

        guard let screen = activeScreen() else { return }
        let viewState = DynamicCallViewState()
        let view = DynamicCallView(event: event, viewState: viewState) { [weak self] in
            self?.dismissCallPopup()
        }
        let hostingView = NSHostingView(rootView: view)
        hostingView.sizingOptions = [.intrinsicContentSize]
        let fittingSize = hostingView.intrinsicContentSize

        // Hug right beneath the macOS menu bar / notch area at top center.
        let visibleFrame = screen.visibleFrame
        let originX = visibleFrame.midX - (fittingSize.width / 2.0)
        let originY = visibleFrame.maxY - fittingSize.height

        let frame = NSRect(x: originX, y: originY, width: fittingSize.width, height: fittingSize.height)
        let panel = FloatingPanel(contentRect: frame)
        panel.contentView = hostingView
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()

        self.callPanel = panel
        self.callViewState = viewState
    }

    private func dismissCallPopupImmediate() {
        guard let panel = callPanel else { return }
        callPanel = nil
        callViewState = nil
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    private func showNotificationPopup(_ event: BSyncEvent) {
        notificationDismissWorkItem?.cancel()
        notificationDismissWorkItem = nil

        if let panel = notificationPanel,
           let hostingView = notificationHostingView,
           let state = notificationState {
            state.isVisible = true
            withAnimation(.easeInOut(duration: 0.16)) {
                hostingView.rootView = NotificationPopupView(
                    event: event,
                    state: state,
                    onDismiss: { [weak self] in
                        self?.dismissNotificationPopup()
                    }
                )
            }
            resizeNotificationPanel(panel: panel, hostingView: hostingView)
            panel.alphaValue = 1.0
            panel.orderFrontRegardless()
        } else {
            let state = NotificationPopupState()
            let view = NotificationPopupView(
                event: event,
                state: state,
                onDismiss: { [weak self] in
                    self?.dismissNotificationPopup()
                }
            )
            let hostingView = NSHostingView(rootView: view)
            hostingView.sizingOptions = [.intrinsicContentSize]
            let panel = FloatingPanel(contentRect: .zero)
            panel.contentView = hostingView

            notificationState = state
            notificationHostingView = hostingView
            notificationPanel = panel

            resizeNotificationPanel(panel: panel, hostingView: hostingView)
            panel.alphaValue = 1.0
            panel.orderFrontRegardless()
        }

        scheduleAutoDismiss()
    }

    private func scheduleAutoDismiss() {
        notificationDismissWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.dismissNotificationPopup()
            }
        }
        notificationDismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.autoDismissSeconds, execute: workItem)
    }

    private func dismissNotificationPopup() {
        notificationDismissWorkItem?.cancel()
        notificationDismissWorkItem = nil

        guard let panel = notificationPanel else { return }
        let state = notificationState
        notificationPanel = nil
        notificationHostingView = nil
        notificationState = nil

        if let state {
            withAnimation(.easeInOut(duration: 0.18)) {
                state.isVisible = false
            }
        }

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak panel] in
            Task { @MainActor in
                panel?.orderOut(nil)
                panel?.contentView = nil
                panel?.close()
            }
        })
    }

    private func resizeNotificationPanel(
        panel: FloatingPanel,
        hostingView: NSHostingView<NotificationPopupView>
    ) {
        guard let screen = activeScreen() else { return }
        hostingView.invalidateIntrinsicContentSize()
        hostingView.layoutSubtreeIfNeeded()

        let intrinsicSize = hostingView.intrinsicContentSize
        let panelWidth = max(intrinsicSize.width, NotificationPopupView.cardWidth + 16.0)
        let exactHeight = min(
            max(intrinsicSize.height, Self.minNotificationPanelHeight),
            Self.maxNotificationPanelHeight
        )
        let screenMaxY = screen.visibleFrame.maxY
        let panelX = screen.visibleFrame.maxX - Self.rightMargin - panelWidth

        panel.setFrame(
            NSRect(
                x: panelX,
                y: screenMaxY - Self.topMargin - exactHeight,
                width: panelWidth,
                height: exactHeight
            ),
            display: true,
            animate: false
        )
    }

    private func activeScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouseLocation) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }
}
