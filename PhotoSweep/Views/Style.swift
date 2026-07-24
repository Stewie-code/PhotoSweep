import SwiftUI

extension Color {
    static let appBackground = Color(red: 0.035, green: 0.045, blue: 0.065)
    static let cardBackground = Color(red: 0.075, green: 0.09, blue: 0.12)
    static let accentCyan = Color(red: 0.18, green: 0.88, blue: 0.92)
    static let keepGreen = Color(red: 0.30, green: 0.90, blue: 0.55)
    static let deleteRed = Color(red: 1.00, green: 0.32, blue: 0.38)
}

extension View {
    func cardStyle() -> some View {
        self
            .padding(18)
            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 22))
            .overlay {
                RoundedRectangle(cornerRadius: 22)
                    .stroke(Color.white.opacity(0.06), lineWidth: 1)
            }
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var tint: Color = .accentCyan
    var foreground: Color = .black

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(foreground)
            .padding(.horizontal, 20)
            .padding(.vertical, 15)
            .frame(maxWidth: .infinity)
            .background(tint.opacity(configuration.isPressed ? 0.75 : 1), in: RoundedRectangle(cornerRadius: 15))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
    }
}
