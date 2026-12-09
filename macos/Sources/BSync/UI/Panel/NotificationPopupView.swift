import BSyncCore
import SwiftUI

@MainActor
final class NotificationDeckState: ObservableObject {
    @Published var items: [BSyncEvent] = []
    @Published var isHovered: Bool = false
    @Published var cardHeights: [String: CGFloat] = [:]
    @Published var hoveredCloseId: String?
    @Published var appearingIds: Set<String> = []
    @Published var dismissingIds: Set<String> = []
}

private struct DeckCardHeightsKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] { [:] }
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct NotificationDeckView: View {
    @ObservedObject var deckState: NotificationDeckState
    let onHoverChanged: (Bool) -> Void
    let onDismiss: (String) -> Void
    let onGeometryUpdated: () -> Void

    private static let cardWidth: CGFloat = 356
    private static let expandedSpacing: CGFloat = 10
    private static let collapsedStepY: CGFloat = 8
    private static let outerHorizontalPadding: CGFloat = 12
    private static let outerVerticalPadding: CGFloat = 8

    private var isExpanded: Bool {
        deckState.isHovered && deckState.items.count > 1
    }

    private func cardOffsetY(for index: Int) -> CGFloat {
        if isExpanded {
            var y: CGFloat = 0
            for idx in 0..<index {
                let id = deckState.items[idx].id
                let height = deckState.cardHeights[id] ?? 86
                y += height + Self.expandedSpacing
            }
            return y
        } else {
            return CGFloat(min(index, 2)) * Self.collapsedStepY
        }
    }

    private func cardScale(for index: Int) -> CGFloat {
        if isExpanded {
            return 1.0
        }
        return max(0.88, 1.0 - CGFloat(min(index, 2)) * 0.04)
    }

    private func cardOpacity(for index: Int, id: String) -> Double {
        if deckState.dismissingIds.contains(id) {
            return 0.0
        }
        if !deckState.appearingIds.contains(id) {
            return 0.0
        }
        if isExpanded {
            return 1.0
        }
        if index == 0 {
            return 1.0
        }
        if index <= 2 {
            return max(0.55, 1.0 - Double(index) * 0.18)
        }
        return 0.0
    }

    private func cardOffsetX(for id: String) -> CGFloat {
        if deckState.dismissingIds.contains(id) || !deckState.appearingIds.contains(id) {
            return 40
        }
        return 0
    }

    private var totalContentHeight: CGFloat {
        guard !deckState.items.isEmpty else { return 0 }
        if isExpanded {
            var total: CGFloat = 0
            for (idx, item) in deckState.items.enumerated() {
                total += (deckState.cardHeights[item.id] ?? 86)
                if idx < deckState.items.count - 1 {
                    total += Self.expandedSpacing
                }
            }
            return total
        } else {
            let topHeight = deckState.cardHeights[deckState.items[0].id] ?? 86
            let peekCount = min(deckState.items.count - 1, 2)
            return topHeight + CGFloat(peekCount) * Self.collapsedStepY
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            ForEach(Array(deckState.items.enumerated()), id: \.element.id) { index, event in
                let isTopCard = index == 0
                let hiddenCount = deckState.items.count - 1
                let showStackBadge = isTopCard && hiddenCount > 0 && !deckState.isHovered

                NotificationCardView(
                    event: event,
                    stackMoreCount: showStackBadge ? hiddenCount : 0,
                    isCloseHovered: deckState.hoveredCloseId == event.id,
                    onCloseHoverChanged: { hovering in
                        deckState.hoveredCloseId = hovering ? event.id : nil
                    },
                    onDismiss: {
                        onDismiss(event.id)
                    }
                )
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: DeckCardHeightsKey.self,
                            value: [event.id: proxy.size.height]
                        )
                    }
                )
                .scaleEffect(cardScale(for: index), anchor: .top)
                .offset(x: cardOffsetX(for: event.id), y: cardOffsetY(for: index))
                .opacity(cardOpacity(for: index, id: event.id))
                .zIndex(Double(deckState.items.count - index))
                .allowsHitTesting(isExpanded || isTopCard)
            }
        }
        .frame(width: Self.cardWidth, height: max(1, totalContentHeight), alignment: .top)
        .padding(.horizontal, Self.outerHorizontalPadding)
        .padding(.vertical, Self.outerVerticalPadding)
        .contentShape(Rectangle())
        .onHover { hovering in
            onHoverChanged(hovering)
        }
        .onPreferenceChange(DeckCardHeightsKey.self) { measured in
            var changed = false
            for (id, height) in measured {
                if abs((deckState.cardHeights[id] ?? 0) - height) > 0.5 {
                    deckState.cardHeights[id] = height
                    changed = true
                }
            }
            if changed {
                onGeometryUpdated()
            }
        }
    }
}

private struct NotificationCardView: View {
    let event: BSyncEvent
    let stackMoreCount: Int
    let isCloseHovered: Bool
    let onCloseHoverChanged: (Bool) -> Void
    let onDismiss: () -> Void

    private var hasTitle: Bool {
        !event.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasBody: Bool {
        !event.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Text(event.appName.isEmpty ? "Notification" : event.appName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color(red: 0.557, green: 0.557, blue: 0.576)) // #8E8E93
                    .lineLimit(1)

                if stackMoreCount > 0 {
                    Text("+\(stackMoreCount) more")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Color.white.opacity(0.85))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(Color.white.opacity(0.10))
                        )
                        .overlay(
                            Capsule()
                                .stroke(Color.white.opacity(0.16), lineWidth: 1)
                        )
                        .transition(.opacity)
                }

                Spacer(minLength: 8)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(isCloseHovered ? .white : Color(red: 0.557, green: 0.557, blue: 0.576))
                        .frame(width: 20, height: 20)
                        .background(
                            Circle()
                                .fill(isCloseHovered ? Color(red: 0.173, green: 0.173, blue: 0.180) : Color(red: 0.08, green: 0.08, blue: 0.09))
                        )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    onCloseHoverChanged(hovering)
                }
                .accessibilityLabel("Close notification")
            }

            if hasTitle {
                Text(event.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            if hasBody {
                ScrollView(.vertical, showsIndicators: true) {
                    Text(event.body)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundColor(Color(white: 0.92))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 220)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 356, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.55), radius: 14, x: 0, y: 6)
    }
}
