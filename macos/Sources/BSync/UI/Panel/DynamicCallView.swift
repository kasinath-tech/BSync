import BSyncCore
import SwiftUI

@MainActor
final class DynamicCallViewState: ObservableObject {
    @Published var isHovered = false
    @Published var isPulsing = false
    @Published var isVisible = false
}

/// Retro curved crescent rotary handset glyph matching BSync's app icon.
struct CrescentHandsetShape: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 108.0
        let originX = rect.minX
        let originY = rect.minY

        func pt(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
            let su = u * 1.38
            let sv = v * 1.38
            let c: CGFloat = 0.7071067811865476
            let svgX = 54.0 + (su * c - sv * c)
            let svgY = 54.0 + (su * c + sv * c)
            return CGPoint(x: originX + svgX * scale, y: originY + svgY * scale)
        }

        var path = Path()
        path.move(to: pt(-24.5, -2.5))
        path.addCurve(to: pt(-13.0, -10.5), control1: pt(-24.0, -8.5), control2: pt(-19.5, -11.0))
        path.addCurve(to: pt(-11.5, -1.5), control1: pt(-10.0, -10.2), control2: pt(-9.5, -4.5))
        path.addCurve(to: pt(11.5, -1.5), control1: pt(-7.0, 4.2), control2: pt(7.0, 4.2))
        path.addCurve(to: pt(13.0, -10.5), control1: pt(9.5, -4.5), control2: pt(10.0, -10.2))
        path.addCurve(to: pt(24.5, -2.5), control1: pt(19.5, -11.0), control2: pt(24.0, -8.5))
        path.addCurve(to: pt(19.5, 9.5), control1: pt(25.2, 3.5), control2: pt(23.5, 7.5))
        path.addCurve(to: pt(-19.5, 9.5), control1: pt(10.5, 14.5), control2: pt(-10.5, 14.5))
        path.addCurve(to: pt(-24.5, -2.5), control1: pt(-23.5, 7.5), control2: pt(-25.2, 3.5))
        path.closeSubpath()
        return path
    }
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
                    .stroke(Color.white.opacity(viewState.isPulsing ? 0.0 : 0.36), lineWidth: 1.5)
                    .frame(width: 38, height: 38)
                    .scaleEffect(viewState.isPulsing ? 1.32 : 1.0)

                Circle()
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 38, height: 38)

                CrescentHandsetShape()
                    .fill(Color.white)
                    .frame(width: 24, height: 24)
                    .opacity(viewState.isPulsing ? 1.0 : 0.82)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text("INCOMING CALL")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.8)
                    .foregroundColor(Color.white.opacity(0.55))

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(callerPrimary)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let callerSecondary {
                        Text(callerSecondary)
                            .font(.system(size: 12, weight: .regular).monospacedDigit())
                            .foregroundColor(Color.white.opacity(0.65))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }

            Spacer(minLength: 4)

            if viewState.isHovered {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(Color.white.opacity(0.70))
                        .frame(width: 20, height: 20)
                        .background(Color.white.opacity(0.10))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .transition(.opacity)
                .accessibilityLabel("Dismiss incoming call alert")
            }
        }
        .padding(.horizontal, 12)
        .frame(minWidth: 300, maxWidth: 340)
        .frame(height: 58)
        .background(
            Capsule()
                .fill(Color.black)
        )
        .overlay(
            Capsule()
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.65), radius: 18, x: 0, y: 8)
        .scaleEffect(viewState.isVisible ? 1.0 : 0.78, anchor: .top)
        .offset(y: viewState.isVisible ? 0 : -14)
        .opacity(viewState.isVisible ? 1.0 : 0.0)
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 22)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                viewState.isHovered = hovering
            }
        }
        .onAppear {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.78)) {
                viewState.isVisible = true
            }
            withAnimation(.easeOut(duration: 1.25).repeatForever(autoreverses: false)) {
                viewState.isPulsing = true
            }
        }
    }
}
