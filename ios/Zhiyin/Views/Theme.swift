import SwiftUI

extension Color {
    static let ground = Color(red: 0.047, green: 0.047, blue: 0.051)
    static let raised = Color(red: 0.11, green: 0.11, blue: 0.122)
    static let ink = Color.white.opacity(0.93)
    static let ink2 = Color.white.opacity(0.62)
    static let ink3 = Color.white.opacity(0.42)
    static let fill = Color.white.opacity(0.1)
    static let paper = Color(red: 0.957, green: 0.953, blue: 0.945)
    static let amber = Color(red: 0.914, green: 0.647, blue: 0.357)
    static let heart = Color(red: 1, green: 0.365, blue: 0.451)
}

extension Font {
    /// One scale, following the size the listener chose for text, up to a third larger.
    static func zy(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        let s = UIFontMetrics.default.scaledValue(for: size)
        return .system(size: min(s, size * 1.34), weight: weight)
    }
}

extension View {
    func h1() -> some View { font(.zy(31, .semibold)).tracking(-0.3).foregroundStyle(Color.ink) }
    func h2() -> some View { font(.zy(20, .semibold)).foregroundStyle(Color.ink) }
}

/// Presses answer at once by giving a little.
struct Press: ButtonStyle {
    var scale = 0.97
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(.rect)      // the whole button answers, not only the lines drawn in it
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.13), value: configuration.isPressed)
    }
}

struct MainButton: View {
    let title: LocalizedStringKey, glyph: Glyph
    var strong = true, bare = false       // bare: the sign alone, where there is no room for the word
    let act: () -> Void

    var body: some View {
        Button { if !Pinch.busy { act() } } label: {
            HStack(spacing: 8) { GlyphView(glyph, 17); if !bare { Text(title).font(.zy(16, .semibold)).lineLimit(1).fixedSize() } }
                .padding(.leading, 15).padding(.trailing, bare ? 15 : 19).frame(height: 46)
                .foregroundStyle(strong ? Color.ground : Color.ink)
                .background(strong ? Color.paper : Color.fill, in: .rect(cornerRadius: 9))
        }.buttonStyle(Press()).accessibilityLabel(Text(title))
    }
}

enum Bump {
    private static let soft = UIImpactFeedbackGenerator(style: .soft), tick = UISelectionFeedbackGenerator()
    static func press() { soft.impactOccurred() }
    static func step() { tick.selectionChanged() }
}

func clock(_ s: Double) -> String {
    let s = max(0, Int(s.rounded()))
    return "\(s / 60):" + String(format: "%02d", s % 60)
}
