import SwiftUI

extension Color {
    static let ink = Color(red: 0x0E / 255, green: 0x1A / 255, blue: 0x2B / 255)
    static let marigold = Color(red: 0xFF / 255, green: 0xD0 / 255, blue: 0x43 / 255)
    static let go = Color(red: 0x5F / 255, green: 0xD3 / 255, blue: 0x8D / 255)
    static let hold = Color(red: 0x9C / 255, green: 0xC2 / 255, blue: 0xFF / 255)
    static let stop = Color(red: 0xFF / 255, green: 0x9A / 255, blue: 0x85 / 255)

    /// Buttons and selection: ink on light backgrounds, marigold on dark ones.
    static let action = Color(uiColor: UIColor { UIColor($0.userInterfaceStyle == .dark ? .marigold : .ink) })
    static let onAction = Color(uiColor: UIColor { UIColor($0.userInterfaceStyle == .dark ? .ink : .white) })
}

extension Font {
    /// Time-clock numerals, used only for times.
    static func clock(_ size: CGFloat) -> Font { .system(size: size, weight: .heavy).width(.compressed).monospacedDigit() }
    static let headline2 = Font.system(.title, weight: .bold).width(.condensed)
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.semibold))
            .frame(maxWidth: 480, minHeight: 56)
            .foregroundStyle(Color.onAction)
            .background(Color.action, in: Capsule())
            .contentShape(Capsule())
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.8 : 1)
    }
}

/// The viewfinder corners from the app icon.
struct Brackets: Shape {
    var arm: CGFloat = 0.2      // of the shorter side

    func path(in rect: CGRect) -> Path {
        let length = min(rect.width, rect.height) * arm, radius = length * 0.45
        var path = Path()
        for (x, y, dx, dy) in [(rect.minX, rect.minY, 1.0, 1.0), (rect.maxX, rect.minY, -1, 1),
                               (rect.maxX, rect.maxY, -1, -1), (rect.minX, rect.maxY, 1, -1)] {
            path.move(to: CGPoint(x: x, y: y + dy * length))
            path.addLine(to: CGPoint(x: x, y: y + dy * radius))
            path.addQuadCurve(to: CGPoint(x: x + dx * radius, y: y), control: CGPoint(x: x, y: y))
            path.addLine(to: CGPoint(x: x + dx * length, y: y))
        }
        return path
    }
}
