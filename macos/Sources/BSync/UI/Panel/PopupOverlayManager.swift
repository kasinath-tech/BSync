import AppKit
import BSyncCore
import SwiftUI

@MainActor
final class PopupOverlayManager {
    private struct ActiveNotification {
        let id: String
        let panel: FloatingPanel
        let viewState: NotificationPopupViewState
        var dismissWorkItem: DispatchWorkItem?
        var isHovered: Bool
    }

    private static let autoDismissSeconds: TimeInterval = 5.0
    private static let maxVisibleNotifications = 5
    private static let panelPadding: CGFloat = 12 // matches SwiftUI outer shadow padding

    private var callPanel: FloatingPanel?
    private var callViewState: DynamicCallViewState?
    private var activeNotifications: [ActiveNotification] = []

    func handle(_ event: BSyncEvent) {
        switch event.type {
        case .call:
            showCallPopup(event)
        case .callEnded:
            dismissCallPopup()
        case .notification:
            showNotificationPopup(event)
        }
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

    private func dismissCallPopup() {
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

    private func dismissCallPopupImmediate() {
        guard let panel = callPanel else { return }
        callPanel = nil
        callViewState = nil
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    private func showNotificationPopup(_ event: BSyncEvent) {
        // Deduplicate by event.id if Android reposts an update to the same notification key.
        if let existingIndex = activeNotifications.firstIndex(where: { $0.id == event.id }) {
            let existing = activeNotifications.remove(at: existingIndex)
            existing.dismissWorkItem?.cancel()
            existing.panel.orderOut(nil)
            existing.panel.contentView = nil
            existing.panel.close()
        }

        while activeNotifications.count >= Self.maxVisibleNotifications {
            let oldest = activeNotifications.removeLast()
            oldest.dismissWorkItem?.cancel()
            oldest.panel.orderOut(nil)
            oldest.panel.contentView = nil
            oldest.panel.close()
        }

        let entryId = event.id
        let viewState = NotificationPopupViewState()
        let view = NotificationPopupView(
            event: event,
            viewState: viewState,
            onHoverChanged: { [weak self] hovering in
                self?.setNotificationHover(id: entryId, hovered: hovering)
            },
            onDismiss: { [weak self] in
                self?.dismissNotification(id: entryId)
            }
        )

        let hostingView = NSHostingView(rootView: view)
        let fittingSize = hostingView.fittingSize

        let panel = FloatingPanel(contentRect: NSRect(origin: .zero, size: fittingSize))
        panel.contentView = hostingView

        let entry = ActiveNotification(
            id: entryId,
            panel: panel,
            viewState: viewState,
            dismissWorkItem: nil,
            isHovered: false
        )
        activeNotifications.insert(entry, at: 0)
        layoutNotifications(animated: true)
        panel.orderFrontRegardless()
        scheduleAutoDismiss(for: entryId)
    }

    private func setNotificationHover(id: String, hovered: Bool) {
        guard let index = activeNotifications.firstIndex(where: { $0.id == id }) else { return }
        activeNotifications[index].isHovered = hovered
        if hovered {
            activeNotifications[index].dismissWorkItem?.cancel()
            activeNotifications[index].dismissWorkItem = nil
        } else {
            scheduleAutoDismiss(for: id)
        }
    }

    private func scheduleAutoDismiss(for id: String) {
        guard let index = activeNotifications.firstIndex(where: { $0.id == id }) else { return }
        activeNotifications[index].dismissWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let current = self.activeNotifications.first(where: { $0.id == id }), !current.isHovered {
                    self.dismissNotification(id: id)
                }
            }
        }
        activeNotifications[index].dismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.autoDismissSeconds, execute: workItem)
    }

    private func dismissNotification(id: String) {
        guard let index = activeNotifications.firstIndex(where: { $0.id == id }) else { return }
        let removed = activeNotifications.remove(at: index)
        removed.dismissWorkItem?.cancel()

        let viewState = removed.viewState
        withAnimation(.easeInOut(duration: 0.20)) {
            viewState.isVisible = false
        }

        let panel = removed.panel
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.20
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak panel] in
            Task { @MainActor in
                panel?.orderOut(nil)
                panel?.contentView = nil
                panel?.close()
            }
        })

        layoutNotifications(animated: true)
    }

    private func layoutNotifications(animated: Bool) {
        guard let screen = activeScreen() else { return }
        let visibleFrame = screen.visibleFrame
        let rightEdge = visibleFrame.maxX - 8.0
        var cursorTopY = visibleFrame.maxY - 8.0

        for item in activeNotifications {
            let size = item.panel.contentView?.fittingSize ?? item.panel.frame.size
            let targetFrame = NSRect(
                x: rightEdge - size.width,
                y: cursorTopY - size.height,
                width: size.width,
                height: size.height
            )
            cursorTopY -= (size.height - (Self.panelPadding * 0.5))

            if animated && item.panel.isVisible {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.22
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    item.panel.animator().setFrame(targetFrame, display: true)
                }
            } else {
                item.panel.setFrame(targetFrame, display: true)
            }
        }
    }

    private func activeScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouseLocation) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }
}
