import SwiftUI

/// Native SwiftUI vector illustration of Samsung Galaxy Buds3 Pro (SM-R630)
/// stem earbuds and charging case with restrained gradients and Light/Dark support.
struct BudsIllustrationView: View {
    let isConnected: Bool
    let isRinging: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(backgroundGradient)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(.primary.opacity(0.08), lineWidth: 1)
                )

            HStack(spacing: 14) {
                earbudSilhouette(isLeft: true)
                caseSilhouette
                earbudSilhouette(isLeft: false)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .frame(height: 68)
        .accessibilityHidden(true)
    }

    private var backgroundGradient: LinearGradient {
        let baseOpacity = colorScheme == .dark ? 0.16 : 0.08
        let accent: Color = isRinging ? .orange : (isConnected ? .accentColor : .secondary)
        return LinearGradient(
            colors: [
                accent.opacity(baseOpacity),
                Color.clear
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private func earbudSilhouette(isLeft: Bool) -> some View {
        let bodyColor: Color = isConnected ? .primary.opacity(0.85) : .secondary.opacity(0.45)
        let bladeColor: Color = isRinging ? .orange : (isConnected ? .accentColor : .secondary.opacity(0.35))

        return VStack(spacing: 0) {
            Capsule()
                .fill(bodyColor)
                .frame(width: 15, height: 11)
                .offset(x: isLeft ? 2 : -2)

            ZStack {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(bodyColor)
                    .frame(width: 6, height: 22)

                // Subtle Buds3 Pro Blade Light strip
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(bladeColor)
                    .frame(width: 1.5, height: 14)
            }
        }
    }

    private var caseSilhouette: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(.quaternary.opacity(0.75))
            .overlay(
                VStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(.primary.opacity(isConnected ? 0.14 : 0.07))
                        .frame(height: 11)
                    Circle()
                        .fill(isConnected ? Color.green : Color.secondary.opacity(0.4))
                        .frame(width: 4.5, height: 4.5)
                }
                .padding(5)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(.primary.opacity(0.12), lineWidth: 1)
            )
            .frame(width: 38, height: 34)
    }
}
