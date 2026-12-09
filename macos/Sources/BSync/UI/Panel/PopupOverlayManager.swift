import AppKit
import BSyncCore
import SwiftUI

@MainActor
final class PopupOverlayManager {
    private static let autoDismissSeconds: TimeInterval = 5.0
    private static let maxVisibleNotifications = 5
    private static let showNotificationsKey = "showNotifications"
    private static let showCallsKey = "showCalls"

    private var callPanel: FloatingPanel?
    private var callViewState: DynamicCallViewState?

    private var notificationDeckPanel: FloatingPanel?
    private var notificationDeckHostingView: NSHostingView<NotificationDeckView>?
    private let deckState = NotificationDeckState()
    private var dismissWorkItems: [String: DispatchWorkItem] = [:]
    private var collapseFrameWorkItem: DispatchWorkItem?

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
        collapseFrameWorkItem?.cancel()
        collapseFrameWorkItem = nil

        for workItem in dismissWorkItems.values {
            workItem.cancel()
        }
        dismissWorkItems.removeAll()

        deckState.items.removeAll()
        deckState.cardHeights.removeAll()
        deckState.appearingIds.removeAll()
        deckState.dismissingIds.removeAll()
        deckState.isHovered = false
        deckState.hoveredCloseId = nil

        if let panel = notificationDeckPanel {
            notificationDeckPanel = nil
            notificationDeckHostingView = nil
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
        let fittingSize = hostingView.fittingSize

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
        ensureDeckPanelExists()

        var isUpdate = false
        if let existingIndex = deckState.items.firstIndex(where: { $0.id == event.id }) {
            isUpdate = true
            dismissWorkItems[event.id]?.cancel()
            deckState.items.remove(at: existingIndex)
        }

        while deckState.items.count >= Self.maxVisibleNotifications {
            let oldest = deckState.items.removeLast()
            dismissWorkItems[oldest.id]?.cancel()
            dismissWorkItems.removeValue(forKey: oldest.id)
            deckState.cardHeights.removeValue(forKey: oldest.id)
            deckState.appearingIds.remove(oldest.id)
            deckState.dismissingIds.remove(oldest.id)
        }

        deckState.dismissingIds.remove(event.id)

        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
            deckState.items.insert(event, at: 0)
            if isUpdate {
                deckState.appearingIds.insert(event.id)
            }
        }

        if !isUpdate {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                    _ = self.deckState.appearingIds.insert(event.id)
                }
            }
        }

        updateDeckPanelFrame(animated: true)
        notificationDeckPanel?.alphaValue = 1.0
        notificationDeckPanel?.orderFrontRegardless()

        if !deckState.isHovered {
            scheduleAutoDismiss(for: event.id)
        }
    }

    private func ensureDeckPanelExists() {
        guard notificationDeckPanel == nil else { return }

        let view = NotificationDeckView(
            deckState: deckState,
            onHoverChanged: { [weak self] hovering in
                self?.handleDeckHoverChanged(hovering)
            },
            onDismiss: { [weak self] id in
                self?.dismissNotification(id: id)
            },
            onGeometryUpdated: { [weak self] in
                self?.updateDeckPanelFrame(animated: true)
            }
        )

        let hostingView = NSHostingView(rootView: view)
        let fittingSize = hostingView.fittingSize
        let panel = FloatingPanel(contentRect: NSRect(origin: .zero, size: fittingSize))
        panel.contentView = hostingView

        notificationDeckHostingView = hostingView
        notificationDeckPanel = panel
    }

    private func handleDeckHoverChanged(_ hovering: Bool) {
        guard deckState.isHovered != hovering else { return }
        collapseFrameWorkItem?.cancel()
        collapseFrameWorkItem = nil

        if hovering {
            // Pause all 5-second auto-dismiss timers while reading the expanded stack.
            for workItem in dismissWorkItems.values {
                workItem.cancel()
            }
            dismissWorkItems.removeAll()

            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                deckState.isHovered = true
            }
            updateDeckPanelFrame(animated: false)
        } else {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                deckState.isHovered = false
            }

            // Resume 5-second auto-dismiss timers for all active cards in the stack.
            for item in deckState.items {
                scheduleAutoDismiss(for: item.id)
            }

            let shrinkItem = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.deckState.isHovered else { return }
                    self.updateDeckPanelFrame(animated: true)
                }
            }
            collapseFrameWorkItem = shrinkItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: shrinkItem)
        }
    }

    private func scheduleAutoDismiss(for id: String) {
        guard !deckState.isHovered else { return }
        dismissWorkItems[id]?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.deckState.isHovered else { return }
                self.dismissNotification(id: id)
            }
        }
        dismissWorkItems[id] = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.autoDismissSeconds, execute: workItem)
    }

    private func dismissNotification(id: String) {
        guard deckState.items.contains(where: { $0.id == id }) else { return }
        dismissWorkItems[id]?.cancel()
        dismissWorkItems.removeValue(forKey: id)

        withAnimation(.easeInOut(duration: 0.20)) {
            _ = deckState.dismissingIds.insert(id)
        }

        let removalWork = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    self.deckState.items.removeAll { $0.id == id }
                }
                self.deckState.cardHeights.removeValue(forKey: id)
                self.deckState.appearingIds.remove(id)
                self.deckState.dismissingIds.remove(id)

                if self.deckState.items.isEmpty {
                    self.closeDeckPanel()
                } else {
                    self.updateDeckPanelFrame(animated: true)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.20, execute: removalWork)
    }

    private func closeDeckPanel() {
        collapseFrameWorkItem?.cancel()
        collapseFrameWorkItem = nil
        deckState.isHovered = false
        deckState.hoveredCloseId = nil

        guard let panel = notificationDeckPanel else { return }
        notificationDeckPanel = nil
        notificationDeckHostingView = nil

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.16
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

    private func updateDeckPanelFrame(animated: Bool) {
        guard let panel = notificationDeckPanel,
              let hostingView = notificationDeckHostingView,
              let screen = activeScreen() else {
            return
        }

        hostingView.layoutSubtreeIfNeeded()
        let size = hostingView.fittingSize
        let visibleFrame = screen.visibleFrame
        let targetFrame = NSRect(
            x: visibleFrame.maxX - size.width - 8.0,
            y: visibleFrame.maxY - size.height - 8.0,
            width: size.width,
            height: size.height
        )

        if animated && panel.isVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.24
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(targetFrame, display: true)
            }
        } else {
            panel.setFrame(targetFrame, display: true)
        }
    }

    private func activeScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouseLocation) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }
}
