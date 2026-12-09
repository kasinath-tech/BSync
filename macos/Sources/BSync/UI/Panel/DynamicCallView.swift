import BSyncCore
import SwiftUI

@MainActor
final class DynamicCallViewState: ObservableObject {
    @Published var isHovered = false
    @Published var isPulsing = false
    @Published var isVisible = false
}

struct DynamicCallView: View {
    let event: BSyncEvent
    @ObservedObject var viewState: DynamicCallViewState
    let onDismiss: () -> Void

    private var callerPrimary: String {
        let trimmedTitle = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBody = event.body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty && trimmedTitle != "Incoming Call" {
            return trimmedTitle
        }
        if !trimmedBody.isEmpty {
            return trimmedBody
        }
        return "Unknown Caller"
    }

    private var callerSecondary: String? {
        let trimmedTitle = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBody = event.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBody.isEmpty,
              trimmedBody != callerPrimary,
              trimmedTitle != "Incoming Call" else {
            return nil
        }
        return trimmedBody
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(viewState.isPulsing ? 0.16 : 0.06))
                    .frame(width: 34, height: 34)
                    .scaleEffect(viewState.isPulsing ? 1.12 : 0.96)

                Image(systemName: "phone.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .opacity(viewState.isPulsing ? 1.0 : 0.72)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Incoming Call")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Color(red: 0.557, green: 0.557, blue: 0.576)) // #8E8E93

                Text(callerPrimary)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                if let callerSecondary {
                    Text(callerSecondary)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundColor(Color(red: 0.557, green: 0.557, blue: 0.576))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(Color(red: 0.557, green: 0.557, blue: 0.576))
                    .frame(width: 22, height: 22)
                    .background(Color(red: 0.11, green: 0.11, blue: 0.118))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(viewState.isHovered ? 1.0 : 0.0)
            .allowsHitTesting(viewState.isHovered)
            .accessibilityLabel("Dismiss incoming call alert")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .frame(minWidth: 270, maxWidth: 360)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color.black)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(Color(red: 0.173, green: 0.173, blue: 0.180), lineWidth: 1) // #2C2C2E
        )
        .shadow(color: .black.opacity(0.65), radius: 18, x: 0, y: 8)
        .scaleEffect(viewState.isVisible ? 1.0 : 0.90)
        .opacity(viewState.isVisible ? 1.0 : 0.0)
        .padding(16)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                viewState.isHovered = hovering
            }
        }
        .onAppear {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                viewState.isVisible = true
            }
            withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) {
                viewState.isPulsing = true
            }
        }
    }
}
