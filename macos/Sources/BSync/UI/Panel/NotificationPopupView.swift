import BSyncCore
import SwiftUI

@MainActor
final class NotificationPopupState: ObservableObject {
    @Published var isVisible: Bool = false
}

struct NotificationPopupView: View {
    let event: BSyncEvent
    @ObservedObject var state: NotificationPopupState
    let onDismiss: () -> Void

    static let cardWidth: CGFloat = 356

    private var hasTitle: Bool {
        !event.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasBody: Bool {
        !event.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center, spacing: 8) {
                Text(event.appName.isEmpty ? "Notification" : event.appName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color(red: 0.557, green: 0.557, blue: 0.576)) // #8E8E93
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Color(red: 0.557, green: 0.557, blue: 0.576))
                        .frame(width: 20, height: 20)
                        .background(
                            Circle()
                                .fill(Color(red: 0.08, green: 0.08, blue: 0.09))
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close notification")
            }

            if hasTitle {
                Text(event.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }

            if hasBody {
                Text(event.body)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundColor(Color(white: 0.92))
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: Self.cardWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.55), radius: 10, x: 0, y: 4)
        .id(event.id)
        .transition(.opacity.combined(with: .offset(x: 16)))
        .offset(x: state.isVisible ? 0 : 28)
        .opacity(state.isVisible ? 1.0 : 0.0)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .onAppear {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                state.isVisible = true
            }
        }
    }
}
