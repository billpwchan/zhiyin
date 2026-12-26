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
    var keys: CGFloat = 0                    // the keyboard
    var quiet = false                        // nobody has touched anything: the song has the screen to itself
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
    /// A hand on the player: what had left the screen comes back.
    func wake() { touched += 1; if quiet { quiet = false } }
    func go(_ open: Bool) {
        guard p != (open ? 1 : 0) else { return }
        withAnimation(Move.stage) { p = open ? 1 : 0 }
    }
    private func settle(_ open: Bool, _ was: CGFloat) {
        withAnimation(Move.stage) { p = open ? 1 : 0 }
        if (was > 0.5) != open { Bump.land() }
        player.isOpen = open
    }

    enum Place { case dock, sleeve, page
        case card                            // the line in the dock while it is tall: thumbs scroll the page from down there, so up and down does nothing
    }

    /// One finger: up and down is the player itself, sideways is the song before or after.
    fileprivate func hand(_ place: Place) -> some Gesture {
        DragGesture(minimumDistance: 9, coordinateSpace: .global).onChanged { [self] g in
            if axis == nil {
                wake()
                axis = abs(g.translation.width) > abs(g.translation.height) ? .horizontal : .vertical
                from = (live, g.translation)
            }
            let x = g.translation.width - from.t.width, y = g.translation.height - from.t.height
            if axis == .vertical {
                if place != .card { Move.held { p = min(1, max(0, from.p - y / travel)) } }
            } else if place != .page {
                let end = x > 0 ? player.index == 0 : player.upcoming.isEmpty, go = end ? x * 0.22 : x
                Move.held { if place.low { slide = go } else { swipe = go } }
            }
        }.onEnded { [self] g in
            let went = g.velocity, was = axis
            axis = nil
            if was == .vertical {
                if place == .card { return }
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
        let far = place.low ? slide : swipe, step = width, aim = far + speed * 0.18
        let on = aim < 0, enough = abs(aim) > (place.low ? 90 : step * 0.4) && (far < 0) == on
        guard enough, on ? !player.upcoming.isEmpty : player.index > 0 else {
            return withAnimation(Move.step) { slide = 0; swipe = 0 }
        }
        Bump.press()
        // the next song starts now; what is on the screen goes on from where the finger left it
        turning = true
        if on { player.next() } else { player.jump(to: player.index - 1) }
        Move.still { if place.low { slide += on ? step : -step } else { swipe += on ? step : -step } }
        Task { @MainActor in withAnimation(Move.step) { slide = 0; swipe = 0 }; turning = false }
    }

    /// The song changed by itself or by a button: the sleeves move along by one.
    func arrive(_ n: Int) {
        guard !turning, abs(n) == 1 else { return }
        Move.still { if p > 0.5 { if face == .sleeve { swipe = CGFloat(n) * width } } else { slide = CGFloat(n) * width } }
        Task { @MainActor in withAnimation(Move.step) { swipe = 0; slide = 0 } }
    }
}

extension Stage.Place { fileprivate var low: Bool { self == .dock || self == .card } }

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
    static let row: CGFloat = 60, tabs: CGFloat = 52, said: CGFloat = 46
    /// YouTube asks for two hundred points, with nothing over them. While a song sounds its window stands in the dock, which grows to hold it: over a page it would lie on somebody's songs.
    static let window: CGFloat = 200, card: CGFloat = 220
    let size: CGSize, safe: EdgeInsets
    var edge: CGFloat { safe.bottom > 0 ? 12 : 8 }
    var foot: CGFloat { safe.bottom > 0 ? safe.bottom - 12 : 8 }
    var screen: CGFloat { safe.bottom > 0 ? 55 : 0 }         // the glass's own corners
    var whole: CGRect { CGRect(origin: .zero, size: size) }

    func dock(song: CGFloat, said: CGFloat, window q: CGFloat) -> CGRect {
        let h = Self.tabs + (Self.row + (Self.card - Self.row) * q) * song + Self.said * said
        return CGRect(x: edge, y: size.height - foot - h, width: size.width - edge * 2, height: h)
    }
    /// While somebody types the dock is away, and the window stands over the keyboard.
    func float(keys: CGFloat) -> CGRect { CGRect(x: size.width - edge - Self.window, y: size.height - keys - 10 - Self.window, width: Self.window, height: Self.window) }
}
