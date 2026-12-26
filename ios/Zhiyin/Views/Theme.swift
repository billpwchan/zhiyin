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
    func h1() -> some View { font(.zy(33, .bold)).tracking(-0.6).foregroundStyle(Color.ink) }
    func h2() -> some View { font(.zy(21, .bold)).tracking(-0.2).foregroundStyle(Color.ink) }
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

/// How things move. Nothing in the app animates with numbers of its own.
extension AnyTransition {
    /// Words in the place of other words: the ones there go first, so nobody has to read two at once.
    static var turn: AnyTransition { .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.15)), removal: .opacity.animation(.easeOut(duration: 0.1))) }
    /// A line taken out of a list is gone before the ones under it come up; put back, it comes once there is room.
    static var gone: AnyTransition { .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.14)), removal: .opacity.animation(.easeOut(duration: 0.08))) }
}

enum Move {
    static let stage = Animation.spring(response: 0.42, dampingFraction: 0.9)       // the player, between the dock and the screen
    static let step = Animation.spring(response: 0.34, dampingFraction: 0.88)       // a sleeve, a line, a row to its place
    static let quick = Animation.easeOut(duration: 0.16)                            // on and off

    /// While a finger holds something, it goes where the finger is, and its speed is kept for the spring that follows.
    static func held(_ change: () -> Void) {
        var t = Transaction(animation: nil)
        t.tracksVelocity = true
        withTransaction(t, change)
    }
    static func still(_ change: () -> Void) {
        var t = Transaction(animation: nil)
        t.disablesAnimations = true
        withTransaction(t, change)
    }
}

/// What the hand feels, one meaning each.
enum Bump {
    private static let soft = UIImpactFeedbackGenerator(style: .soft), light = UIImpactFeedbackGenerator(style: .light), firm = UIImpactFeedbackGenerator(style: .rigid), tick = UISelectionFeedbackGenerator()
    static func press() { soft.impactOccurred() }                       // a button that does something to the music
    static func step() { tick.selectionChanged() }                      // one more along a row of choices
    static func land() { light.impactOccurred(intensity: 0.7) }         // something arrived where it belongs
    static func wall() { firm.impactOccurred(intensity: 0.5) }          // no further
    /// Two beats, the second softer.
    static func love() {
        light.impactOccurred(intensity: 0.9)
        Task { try? await Task.sleep(for: .milliseconds(110)); soft.impactOccurred(intensity: 0.7) }
    }
}

func clock(_ s: Double) -> String {
    let s = max(0, Int(s.rounded()))
    return "\(s / 60):" + String(format: "%02d", s % 60)
}
func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
func mix(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect { CGRect(x: mix(a.minX, b.minX, t), y: mix(a.minY, b.minY, t), width: mix(a.width, b.width, t), height: mix(a.height, b.height, t)) }
/// 0 before a, 1 after b, straight between.
func ramp(_ t: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { min(1, max(0, (t - a) / (b - a))) }
