import SwiftUI

/// The player is one thing with two resting places: the dock at the bottom and the whole screen. `p` says how far it is
/// between them, and every piece is drawn from it, so a finger can take hold anywhere on the way, up or down.
@Observable
final class Stage {
    static let shared = Stage()
    enum Face { case sleeve, words, queue }

    private(set) var p: CGFloat = 0
    private(set) var face = Face.sleeve
    var swipe: CGFloat = 0                   // the sleeve pushed aside, in points of the open player
    var slide: CGFloat = 0                   // the line in the dock pushed aside
    var room = CGRect.zero                   // where the sleeve stands in the open player
    var spot = CGRect.zero                   // and beside the words
    var corner = UnitPoint.bottomTrailing    // where YouTube's window waits while a page is read
    var carry = CGSize.zero                  // that window in the hand
    var keys: CGFloat = 0                    // the keyboard
    var quiet = false                        // the words have the screen to themselves
    var touched = 0

    @ObservationIgnored var live: CGFloat = 0            // p as it is drawn this very frame
    @ObservationIgnored var travel: CGFloat = 700        // from the dock to the top
    @ObservationIgnored var width: CGFloat = 400
    @ObservationIgnored private var axis: Axis?
    @ObservationIgnored private var from: (p: CGFloat, t: CGSize) = (0, .zero)
    @ObservationIgnored private(set) var turning = false     // a finger is changing the song: it has moved already
    @ObservationIgnored private var player: Player { .shared }

    func show(_ f: Face) {
        guard f != face else { return }
        quiet = false; touched += 1
        withAnimation(Move.stage) { face = f }
    }
    func go(_ open: Bool) {
        guard p != (open ? 1 : 0) else { return }
        withAnimation(Move.stage) { p = open ? 1 : 0 }
    }
    private func settle(_ open: Bool, _ was: CGFloat) {
        withAnimation(Move.stage) { p = open ? 1 : 0 }
        if (was > 0.5) != open { Bump.land() }
        player.isOpen = open
    }

    enum Place { case dock, sleeve, page }

    /// One finger: up and down is the player itself, sideways is the song before or after.
    fileprivate func hand(_ place: Place) -> some Gesture {
        DragGesture(minimumDistance: 9, coordinateSpace: .global).onChanged { [self] g in
            if axis == nil {
                axis = abs(g.translation.width) > abs(g.translation.height) ? .horizontal : .vertical
                from = (live, g.translation)
            }
            let x = g.translation.width - from.t.width, y = g.translation.height - from.t.height
            if axis == .vertical {
                Move.held { p = min(1, max(0, from.p - y / travel)) }
            } else if place != .page {
                let end = x > 0 ? player.index == 0 : player.upcoming.isEmpty, go = end ? x * 0.22 : x
                Move.held { if place == .dock { slide = go } else { swipe = go } }
            }
        }.onEnded { [self] g in
            let went = g.velocity, was = axis
            axis = nil
            if was == .vertical {
                let aim = live - went.height / travel * 0.2
                settle(aim > (from.p > 0.5 ? 0.7 : 0.25), from.p)
            } else if place != .page { turn(place, went.width) }
        }
    }

    /// The finger was taken away by something else (a call, another gesture): nothing stays half-way.
    fileprivate func dropped() {
        guard axis != nil else { return }
        axis = nil
        settle(live > 0.5, from.p)
        withAnimation(Move.step) { slide = 0; swipe = 0 }
    }

    private func turn(_ place: Place, _ speed: CGFloat) {
        let far = place == .dock ? slide : swipe, step = width, aim = far + speed * 0.18
        let on = aim < 0, enough = abs(aim) > (place == .dock ? 90 : step * 0.4) && (far < 0) == on
        guard enough, on ? !player.upcoming.isEmpty : player.index > 0 else {
            return withAnimation(Move.step) { slide = 0; swipe = 0 }
        }
        Bump.press()
        // the next song starts now; what is on the screen goes on from where the finger left it
        turning = true
        if on { player.next() } else { player.jump(to: player.index - 1) }
        Move.still { if place == .dock { slide += on ? step : -step } else { swipe += on ? step : -step } }
        Task { @MainActor in withAnimation(Move.step) { slide = 0; swipe = 0 }; turning = false }
    }

    /// The song changed by itself or by a button: the sleeves move along by one.
    func arrive(_ n: Int) {
        guard !turning, abs(n) == 1 else { return }
        Move.still { if p > 0.5 { if face == .sleeve { swipe = CGFloat(n) * width } } else { slide = CGFloat(n) * width } }
        Task { @MainActor in withAnimation(Move.step) { swipe = 0; slide = 0 } }
    }

    /// YouTube's window goes to whichever corner it is thrown at.
    func toss(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global).onChanged { [self] g in Move.held { carry = g.translation } }
            .onEnded { [self] g in
                let to = g.predictedEndTranslation
                let x = (corner.x == 1 ? size.width - 112 : 112) + to.width, y = (corner.y == 1 ? size.height * 0.68 : size.height * 0.2) + to.height
                withAnimation(Move.step) { corner = UnitPoint(x: x > size.width / 2 ? 1 : 0, y: y > size.height * 0.45 ? 1 : 0); carry = .zero }
                Bump.land()
            }
    }
}

extension View {
    /// This part of the player can be taken hold of. `beside`: what lies under it hears the finger too.
    func held(_ place: Stage.Place, beside: Bool = false, on: Bool = true) -> some View { modifier(Handle(place: place, beside: beside, on: on)) }
}
private struct Handle: ViewModifier {
    let place: Stage.Place, beside: Bool, on: Bool
    @GestureState private var down = false
    func body(content: Content) -> some View {
        let g = Stage.shared.hand(place).updating($down) { _, d, _ in d = true }
        Group {
            if beside { content.simultaneousGesture(g, including: on ? .all : .subviews) } else { content.gesture(g, including: on ? .all : .subviews) }
        }
        .onChange(of: down) { if !down { Task { @MainActor in Stage.shared.dropped() } } }
    }
}

/// Where the pieces stand on this screen.
struct Plan {
    static let row: CGFloat = 60, tabs: CGFloat = 52, said: CGFloat = 46, window: CGFloat = 200     // YouTube asks for two hundred points, with nothing over them
    let size: CGSize, safe: EdgeInsets
    var edge: CGFloat { safe.bottom > 0 ? 12 : 8 }
    var foot: CGFloat { safe.bottom > 0 ? safe.bottom - 12 : 8 }
    var screen: CGFloat { safe.bottom > 0 ? 55 : 0 }         // the glass's own corners
    var whole: CGRect { CGRect(origin: .zero, size: size) }

    func dock(song: CGFloat, said: CGFloat) -> CGRect {
        let h = Self.tabs + Self.row * song + Self.said * said
        return CGRect(x: edge, y: size.height - foot - h, width: size.width - edge * 2, height: h)
    }
    func float(_ corner: UnitPoint, above y: CGFloat, keys: CGFloat, carry: CGSize) -> CGRect {
        let low = min(y, keys > 0 ? size.height - keys : y) - 10 - Self.window, high = safe.top + 4
        return CGRect(x: (corner.x == 1 ? size.width - edge - Self.window : edge) + carry.width, y: (corner.y == 1 ? low : high) + carry.height, width: Self.window, height: Self.window)
    }
}
