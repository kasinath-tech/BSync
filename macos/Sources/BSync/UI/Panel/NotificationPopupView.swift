import BSyncCore
import SwiftUI

@MainActor
final class NotificationPopupViewState: ObservableObject {
    @Published var isCloseHovered = false
    @Published var isVisible = false
}

struct NotificationPopupView: View {
    let event: BSyncEvent
    @ObservedObject var viewState: NotificationPopupViewState
    let onHoverChanged: (Bool) -> Void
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

                Spacer(minLength: 8)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(viewState.isCloseHovered ? .white : Color(red: 0.557, green: 0.557, blue: 0.576))
                        .frame(width: 20, height: 20)
                        .background(
                            Circle()
                                .fill(viewState.isCloseHovered ? Color(red: 0.173, green: 0.173, blue: 0.180) : Color(red: 0.08, green: 0.08, blue: 0.09))
                        )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    viewState.isCloseHovered = hovering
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
                .frame(maxHeight: 260)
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
                .stroke(Color(red: 0.173, green: 0.173, blue: 0.180), lineWidth: 1) // #2C2C2E
        )
        .shadow(color: .black.opacity(0.55), radius: 14, x: 0, y: 6)
        .offset(x: viewState.isVisible ? 0 : 28)
        .opacity(viewState.isVisible ? 1.0 : 0.0)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .onHover { hovering in
            onHoverChanged(hovering)
        }
        .onAppear {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                viewState.isVisible = true
            }
        }
    }
}
