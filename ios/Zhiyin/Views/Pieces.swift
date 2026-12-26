import SwiftUI

/// Where a tap can lead, from anywhere.
enum Place: Hashable {
    case kind(Lane), artist(id: String?, name: String), album(id: String, name: String), asked(Asked)

    /// The name of its picture on the page that leads there.
    var picture: String {
        switch self {
        case .kind(let l): "kind " + l.k
        case .artist(let id, let name): "artist " + (id ?? name)
        case .album(let id, _): "album " + id
        case .asked(let a): "asked " + a.id
        }
    }
}

@Observable
final class Way {
    enum Tab: Int, CaseIterable { case today, music, search }
    var tab = Tab.today
    var paths: [Tab: [Place]] = [:]
    var again = 0                            // the tab they are on, pressed once more
    var settings = false
    var typing = false                       // the keyboard is up: the dock makes room
    var from: [Place: String] = [:]          // pages that grew out of a picture
    var face: [Place: String] = [:]          // and that picture, so the page has it before it is read

    /// `grown`: from its picture, which grows into the page.
    func open(_ p: Place, grown: Bool = false, face: String? = nil) {
        guard !Pinch.busy else { return }
        Player.shared.isOpen = false
        guard paths[tab]?.last != p else { return }
        from[p] = grown ? p.picture : nil
        if let face { self.face[p] = face }
        paths[tab, default: []].append(p)
    }
    func press(_ t: Tab) {
        if t == tab { if paths[t]?.isEmpty == false { paths[t] = [] } else { again += 1 } } else { tab = t }
    }
}

struct SongTitle: View {
    let song: Song
    var size: CGFloat = 16, weight = Font.Weight.regular, lines = 1
    var body: some View {
        Text("\(Text(verbatim: song.name).font(.zy(size, weight)).foregroundStyle(Color.ink))\(Text(verbatim: song.side.isEmpty ? "" : "  " + song.side).font(.zy(size * 0.84)).foregroundStyle(Color.ink3))" as LocalizedStringKey)
            .lineLimit(lines)
    }
}

struct Heart: View {
    let song: Song
    var size: CGFloat = 20
    var quiet = false                        // among many: it says yes without shouting
    @State private var beat = 0
    @State private var fresh = false         // just pressed: red for a moment, whatever the place
    var body: some View {
        let on = Shelf.shared.isLiked(song)
        Button {
            guard !Pinch.busy else { return }
            if on { Bump.press() } else { Bump.love(); beat += 1; fresh = true; Task { try? await Task.sleep(for: .seconds(1.2)); fresh = false } }
            Shelf.shared.like(song, !on)
        } label: {
            ZStack {
                GlyphView(.heart, size).foregroundStyle(quiet ? Color.ink3 : Color.ink2).opacity(on ? 0 : 1)
                GlyphView(.heartFull, size).foregroundStyle(quiet && !fresh ? Color.ink2 : Color.heart).scaleEffect(on ? 1 : 0.4).opacity(on ? 1 : 0)
            }
            .animation(Move.step, value: on).animation(.easeOut(duration: 0.4), value: fresh)
            .keyframeAnimator(initialValue: 1.0, trigger: beat) { v, k in v.scaleEffect(k) } keyframes: { _ in
                SpringKeyframe(1.28, duration: 0.13); SpringKeyframe(1, duration: 0.12); SpringKeyframe(1.12, duration: 0.11); SpringKeyframe(1, duration: 0.2)
            }
            .frame(width: 44, height: 44).contentShape(.rect)
        }
        .buttonStyle(Press(scale: 0.86))
        .accessibilityLabel(on ? Text("不再喜欢") : Text("喜欢"))
    }
}

/// Three bars that move while the song does.
struct Beat: View {
    var on: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !on)) { t in
            let x = t.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2.5) {
                ForEach(0 ..< 3) { i in
                    Capsule().fill(.white).frame(width: 3, height: on ? 5 + 5 * (1 + sin(x * (5.1 + Double(i) * 1.3) + Double(i) * 2)) : 4)
                }
            }.frame(height: 15, alignment: .bottom)
        }
    }
}

/// Everything that can be done with a song, the same wherever it is held or its dots are pressed.
struct Doings: View {
    let song: Song
    var body: some View {
        let on = Shelf.shared.isLiked(song)
        Button { Bump.press(); Player.shared.putNext(song) } label: { Label("下一首放", systemImage: "text.line.first.and.arrowtriangle.forward") }
        Button { on ? Bump.press() : Bump.love(); Shelf.shared.like(song, !on) } label: { Label(on ? "不再喜欢" : "喜欢", systemImage: on ? "heart.slash" : "heart") }
        Divider()
        Leads(song: song)
        ShareLink(item: URL(string: "https://music.youtube.com/watch?v=\(song.v)")!) { Label("分享", systemImage: "square.and.arrow.up") }
        Divider()
        if Shelf.shared.isHidden(song) {
            Button { Bump.press(); Shelf.shared.hide(song, false) } label: { Label("放回来", systemImage: "arrow.uturn.backward") }
        } else {
            Button(role: .destructive) { Player.shared.dismiss(song) } label: { Label("不想听", systemImage: "xmark") }.tint(.red)
        }
    }
}
struct SongMenu: ViewModifier {
    let song: Song
    func body(content: Content) -> some View { content.contextMenu { Doings(song: song) } }
}

struct SongRow: View {
    let song: Song
    var tag: String?
    var number: Int?
    var mine = false                         // a page of songs they like: the heart would say it again on every line
    let play: () -> Void
    private var player: Player { .shared }

    var body: some View {
        let here = player.marked == song, out = mine && Shelf.shared.isHidden(song)
        HStack(spacing: 13) {
            Button(action: play) {
                HStack(spacing: 13) {
                    if let number {
                        ZStack { if here { Beat(on: player.sounding) } else { Text("\(number)").font(.zy(15.5)).monospacedDigit().foregroundStyle(Color.ink3) } }.frame(width: 28)
                    } else {
                        Cover(song, 50, corner: 5).overlay { Color.black.opacity(here ? 0.5 : 0).clipShape(.rect(cornerRadius: 5)).overlay { if here { Beat(on: player.sounding) } } }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        SongTitle(song: song, size: 16.5, weight: here ? .semibold : .regular)
                        HStack(spacing: 6) {
                            if let tag { Text(LocalizedStringKey(tag)).font(.zy(12, .medium)).foregroundStyle(Color.amber) }
                            Text(song.artists).font(.zy(14)).foregroundStyle(Color.ink2).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                }.padding(.vertical, 7).contentShape(.rect)
            }.buttonStyle(Press(scale: 0.98))
            if mine {
                Menu { Doings(song: song) } label: { GlyphView(.more, 21).foregroundStyle(Color.ink3).frame(width: 44, height: 44).contentShape(.rect) }.padding(.trailing, -11).accessibilityLabel(Text("更多"))
            } else { Heart(song: song, quiet: true).padding(.trailing, -11) }
        }
        .opacity(out ? 0.4 : 1)
        .modifier(SongMenu(song: song)).modifier(Sideways(song: song))
        .accessibilityElement(children: .combine)
    }
}

/// A line pushed aside does something at once: to the right it plays next, to the left it goes away.
private struct Sideways: ViewModifier {
    let song: Song
    @State private var x: CGFloat = 0
    @State private var ripe = false
    @State private var wide: CGFloat = 400
    private static let far: CGFloat = 76
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { wide = $0 }.offset(x: x)
            .background(alignment: x > 0 ? .leading : .trailing) {
                if x != 0 {
                    GlyphView(x > 0 ? .next : .no, 22, pen: 2.2).foregroundStyle(ripe ? Color.ground : Color.ink2)
                        .frame(width: 44, height: 44).background(ripe ? (x > 0 ? Color.amber : Color.paper) : Color.fill, in: .circle)
                        .scaleEffect(ripe ? 1 : 0.8 + 0.2 * min(1, abs(x) / Self.far)).opacity(Double(min(1, abs(x) / 40))).animation(Move.quick, value: ripe)
                        .accessibilityHidden(true)
                }
            }
            .gesture(Aside { d in
                guard let d else {
                    guard ripe, x < 0 else {
                        if ripe { Player.shared.putNext(song) }
                        ripe = false
                        return withAnimation(Move.step) { x = 0 }
                    }
                    // pushed away it goes on out, and only then do the others close up. In a list that keeps it, it comes back dimmed
                    return withAnimation(.easeOut(duration: 0.16)) { x = -wide - 60 } completion: {
                        ripe = false
                        Player.shared.dismiss(song)
                        Task { try? await Task.sleep(for: .milliseconds(450)); withAnimation(Move.step) { x = 0 } }
                    }
                }
                let far = abs(d) > Self.far
                x = far ? (d > 0 ? 1 : -1) * (Self.far + (abs(d) - Self.far) * 0.35) : d
                if far != ripe { ripe = far; if far { Bump.land() } else { Bump.step() } }
            })
    }
}

/// A finger going sideways over a line of a list that scrolls up and down. The very edge stays for going back.
struct Aside: UIGestureRecognizerRepresentable {
    static let name = "zy.aside"
    let change: (CGFloat?) -> Void
    final class Only: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let g = g as? UIPanGestureRecognizer, let v = g.view else { return false }
            let s = g.velocity(in: v)
            return abs(s.x) > abs(s.y) * 1.6 && g.location(in: v.window).x > 36
        }
    }
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Only { Only() }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let g = UIPanGestureRecognizer()
        g.name = Self.name; g.maximumNumberOfTouches = 1; g.delegate = context.coordinator
        return g
    }
    func handleUIGestureRecognizerAction(_ g: UIPanGestureRecognizer, context: Context) {
        switch g.state {
        case .began, .changed: change(g.translation(in: g.view).x)
        case .ended, .cancelled, .failed: change(nil)
        default: break
        }
    }
}

struct SongList: View {
    let songs: [Song]
    var kinds: [String: String] = [:]
    var numbered = false
    var mine = false
    var all: [Song]?                         // the list a tap plays through, when only part of it shows
    var src = "pick"
    var still = false                        // another list each time, not one that changes: nothing slides
    var alone = false                        // found by looking for one: the others are not what comes next
    @Environment(\.home) private var home

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(songs.enumerated()), id: \.element.v) { i, s in
                SongRow(song: s, tag: kinds[s.v] == "new" ? "新" : kinds[s.v] == "again" ? "再听" : nil, number: numbered ? i + 1 : nil, mine: mine) {
                    if alone { Player.shared.play(alone: s) } else { Player.shared.play(all ?? songs, at: (all ?? songs).firstIndex(of: s) ?? i, src: src, home: home) }
                }.transition(.gone)
            }
        }.padding(.horizontal, 20).animation(still ? nil : Move.step, value: songs.count)
    }
}

struct SongCard: View {
    let song: Song, side: CGFloat
    var titled = true
    let play: () -> Void
    var body: some View {
        let here = Player.shared.marked == song
        Button(action: play) {
            VStack(alignment: .leading, spacing: 0) {
                Cover(song, side, corner: titled ? 4 : 2)
                    .overlay { if here { ZStack { Color.black.opacity(0.5); if side > 40 { Beat(on: Player.shared.sounding) } }.clipShape(.rect(cornerRadius: 4)) } }
                if titled {
                    SongTitle(song: song, size: 13.5, weight: here ? .semibold : .regular).padding(.top, 7)
                    Text(song.artists).font(.zy(12.5)).foregroundStyle(Color.ink2).lineLimit(1).padding(.top, 1)
                }
            }.frame(width: side, alignment: .leading)
        }
        .buttonStyle(Press()).modifier(SongMenu(song: song))
        .accessibilityLabel(Text(verbatim: "\(song.name)\(Say.comma)\(song.artists)"))
    }
}

struct Shelve<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(title).h2().padding(.horizontal, 20).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) { content }.padding(.horizontal, 20).scrollTargetLayout()
            }.scrollTargetBehavior(.viewAligned(limitBehavior: .never))
        }.padding(.top, 38)
    }
}

struct FaceTile: View {
    let face: Face
    @Environment(Way.self) private var way
    var body: some View {
        Button { way.open(.artist(id: face.id, name: face.name), grown: true, face: face.thumb) } label: {
            VStack(spacing: 8) {
                Cover(face.thumb, 104, corner: 52).grows(.artist(id: face.id, name: face.name), corner: 52)
                Text(face.name).font(.zy(13.5)).foregroundStyle(Color.ink).lineLimit(1)
            }.frame(width: 104)
        }.buttonStyle(Press())
    }
}

/// A page: its picture at the top, going up under the clock; then what it has. Once the picture has gone the name stands
/// in a line at the top, with the play button beside it.
struct Page<Head: View, Content: View>: View {
    let name: String
    var home = ""                            // the name of its list for the player
    var pushed = false
    var cover = ""                           // what gives the page its light
    var tall: CGFloat = 0                    // how far down the head reaches: where the name goes out of sight
    var songs: [Song] = []
    var src = "station"
    var again: (() async -> Void)?           // pulled down and let go: read once more
    @ViewBuilder let head: Head
    @ViewBuilder let content: Content
    @Environment(\.plan) private var plan
    @Environment(Way.self) private var way
    @State private var top = ScrollPosition(edge: .top)
    @State private var gone = false
    @State private var pull = Pull()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { head; content }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 30)
        }
        .ignoresSafeArea(edges: .top).aboveDock().coordinateSpace(.named("page"))
        .scrollIndicators(.hidden).scrollPosition($top)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > tall - plan.safe.top - 60 } action: { gone = $1 }
        // the system's own way moves the page's zero while the page is in the hand, and the picture jumps with it
        .onScrollGeometryChange(for: CGFloat.self) { max(0, -$0.contentOffset.y - $0.contentInsets.top) } action: { _, y in if again != nil { pull.by = y } }
        .onScrollPhaseChange { was, _ in
            guard was == .interacting, let again, pull.by > Pull.far, !pull.busy else { return }
            Bump.land(); pull.busy = true
            Task { async let least: Void = Task.sleep(for: .milliseconds(700)); await again(); try? await least; pull.busy = false }
        }
        .background(alignment: .top) { PageLight(cover: cover) }
        .overlay(alignment: .top) { if again != nil { PullArc(pull: pull).padding(.top, plan.safe.top + 14) } }
        .overlay(alignment: .top) { TopLine(name: name, pushed: pushed, shown: gone, songs: songs, src: src) }
        .onChange(of: way.again) { if !pushed { withAnimation(.easeOut(duration: 0.3)) { top.scrollTo(edge: .top) } } }
        .environment(\.home, home)
        .bare()
    }
}

/// How far a page is pulled down past its top. An arc closes as it goes; closed and let go, it turns until the page is there.
@Observable final class Pull {
    static let far: CGFloat = 96
    var by: CGFloat = 0
    var busy = false
}
private struct PullArc: View {
    let pull: Pull
    var body: some View {
        let k = min(1, max(0, (pull.by - 24) / (Pull.far - 24)))
        ZStack {
            if pull.busy { Turning(pen: 2.6).transition(.opacity) }
            else { Circle().trim(from: 0, to: 0.08 + 0.92 * k).stroke(style: StrokeStyle(lineWidth: 2.6, lineCap: .round)).rotationEffect(.degrees(-90)).opacity(k) }
        }
        .foregroundStyle(.white).shadow(color: .black.opacity(0.35), radius: 6).frame(width: 24, height: 24).animation(Move.quick, value: pull.busy)
        .sensoryFeedback(.selection, trigger: k == 1) { $1 }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The page's own colour, from its picture, going out downwards.
struct PageLight: View {
    let cover: String
    @State private var light: UIImage?
    var body: some View {
        ZStack(alignment: .top) {
            Color.ground
            if let light = light ?? Covers.shared.litAlready(cover)?.image {
                Image(uiImage: light).resizable().frame(height: 760).opacity(0.92)
                    .mask { LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.8), location: 0.45), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }.transition(.opacity)
            }
        }
        .ignoresSafeArea().accessibilityHidden(true)
        .onAppear { light = Covers.shared.litAlready(cover)?.image }
        .task(id: cover) { if !cover.isEmpty, light == nil, let l = await Covers.shared.light(cover), !Task.isCancelled { withAnimation(.easeOut(duration: 0.4)) { light = l.image } } }
    }
}

struct TopLine: View {
    let name: String, pushed: Bool, shown: Bool
    var songs: [Song] = [], src = "station"
    @Environment(\.dismiss) private var dismiss
    @Environment(\.plan) private var plan
    var body: some View {
        ZStack {
            Text(name).font(.zy(17, .semibold)).foregroundStyle(Color.ink).lineLimit(1).padding(.horizontal, 64).opacity(shown ? 1 : 0).offset(y: shown ? 0 : 6)
            HStack {
                if pushed {
                    Button { dismiss() } label: {
                        GlyphView(.back, 21, pen: 2.2).foregroundStyle(Color.ink).offset(x: -1).frame(width: 38, height: 38)
                            .background { Circle().fill(.black.opacity(shown ? 0 : 0.34)) }.frame(width: 48, height: 48).contentShape(.rect)
                    }.buttonStyle(Press(scale: 0.88)).accessibilityLabel(Text("返回"))
                }
                Spacer()
                if shown, !songs.isEmpty { PlayDisc(songs: songs, src: src, side: 36).frame(width: 48, height: 48).transition(.scale(scale: 0.6).combined(with: .opacity)) }
            }.padding(.horizontal, 10)
        }
        .frame(maxWidth: .infinity).frame(height: 48).padding(.top, plan.safe.top)
        .background { Rectangle().fill(.ultraThinMaterial).overlay(Color.ground.opacity(0.62)).mask { LinearGradient(stops: [.init(color: .black, location: 0.72), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }.padding(.bottom, -18).opacity(shown ? 1 : 0).allowsHitTesting(false) }
        .animation(Move.quick, value: shown).ignoresSafeArea(edges: .top)
    }
}

/// Plays a page, and is the pause button while that page's list is on. The same song on another page's list doesn't count.
struct PlayDisc: View {
    let songs: [Song]
    var src = "station"
    var side: CGFloat = 60
    @Environment(\.home) private var home
    private var player: Player { .shared }
    var body: some View {
        let here = player.home == home && player.marked.map(songs.contains) == true, on = here && player.playing
        Button {
            guard !Pinch.busy else { return }
            Bump.press()
            if here { player.toggle() } else { player.play(songs, at: player.place(in: songs, of: home), src: src, home: home) }
        } label: {
            PlayGlyph(on: on, size: side * 0.44, waits: here && player.waits).foregroundStyle(Color.ground).frame(width: side, height: side).background(Color.paper, in: .circle)
        }
        .buttonStyle(Press(scale: 0.9)).opacity(songs.isEmpty ? 0.4 : 1).disabled(songs.isEmpty)
        .accessibilityLabel(on ? Text("暂停") : Text("播放"))
    }
}

/// A picture from edge to edge at the top of a page, with the page's name on it. Pulled down it grows; scrolled away it
/// goes slower than the page.
struct Poster<Words: View>: View {
    let cover: String, tall: CGFloat
    @ViewBuilder let words: Words
    @Environment(\.plan) private var plan
    var body: some View {
        let w = plan.size.width
        ZStack(alignment: .bottomLeading) {
            Cover(cover, max(w, tall), corner: 0)
                .frame(width: w, height: tall).clipped()
                .overlay { LinearGradient(stops: [.init(color: .black.opacity(0.34), location: 0), .init(color: .black.opacity(0), location: 0.24), .init(color: .black.opacity(0), location: 0.45), .init(color: .black.opacity(0.5), location: 0.8)], startPoint: .top, endPoint: .bottom) }
                // it goes out into the page's own light: no line where it ends
                .mask { LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.5), .init(color: .black.opacity(0.62), location: 0.68), .init(color: .black.opacity(0.2), location: 0.86), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
                .visualEffect { c, g in
                    // where it is on the page itself: the scroll view moves its own zero when it starts to refresh
                    let y = g.frame(in: .named("page")).minY, k = y > 0 ? 1 + y / max(1, g.size.height) : 1
                    return c.scaleEffect(k, anchor: .bottom).offset(y: y < 0 ? -y * 0.32 : 0)
                }
            words.padding(.horizontal, 20).padding(.bottom, 6)
        }.frame(width: w, height: tall)
    }
}

extension View {
    /// A page draws its own top, and the swipe back stays.
    func bare() -> some View {
        toolbar(.hidden, for: .navigationBar).containerBackground(.clear, for: .navigation).background { SwipeBack().accessibilityHidden(true) }
    }
    /// Room under the last line for the dock, and for YouTube's window while it stands there.
    func aboveDock() -> some View { modifier(AboveDock()) }
    /// This picture grows into the page it leads to.
    func grows(_ p: Place, corner: CGFloat) -> some View { modifier(Grows(id: p.picture, corner: corner)) }
}

private struct AboveDock: ViewModifier {
    @Environment(\.plan) private var plan
    func body(content: Content) -> some View {
        let d = plan.dock(song: Player.shared.current == nil ? 0 : 1, said: 0, window: Player.shared.needsWindow ? 1 : 0)
        content.safeAreaPadding(.bottom, plan.size.height - d.minY - plan.safe.bottom)
    }
}
private struct Grows: ViewModifier {
    let id: String, corner: CGFloat
    @Environment(\.pictures) private var space
    func body(content: Content) -> some View {
        if let space { content.matchedTransitionSource(id: id, in: space) { $0.clipShape(.rect(cornerRadius: corner)) } } else { content }
    }
}

/// Hiding the navigation bar turns its swipes off; this turns them on again. From the edge it wins over a row of covers
/// that scrolls sideways; anywhere else the row wins.
private struct SwipeBack: UIViewControllerRepresentable {
    final class Host: UIViewController, UIGestureRecognizerDelegate {
        private weak var nav: UINavigationController?
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            nav = navigationController
            for g in [nav?.interactivePopGestureRecognizer, nav?.interactiveContentPopGestureRecognizer].compactMap(\.self) { g.delegate = self; g.isEnabled = true }
        }
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { (nav?.viewControllers.count ?? 0) > 1 }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy o: UIGestureRecognizer) -> Bool { g === nav?.interactivePopGestureRecognizer && o.view is UIScrollView }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRequireFailureOf o: UIGestureRecognizer) -> Bool {
            guard g === nav?.interactiveContentPopGestureRecognizer else { return false }
            if o.name == Aside.name { return true }
            guard let v = o.view as? UIScrollView else { return false }
            return v.contentSize.width > v.bounds.width + 1
        }
    }
    func makeUIViewController(context: Context) -> Host { Host() }
    func updateUIViewController(_ c: Host, context: Context) {}
}

struct Failed: View {
    var text: LocalizedStringKey = "这一页没有读出来"
    var retry: (() async -> Void)?      // nil: nothing would come of it
    @State private var busy = false
    var body: some View {
        VStack(spacing: 18) {
            Text(text).font(.zy(17)).foregroundStyle(Color.ink2).multilineTextAlignment(.center)
            if let retry { Button { Task { busy = true; await retry(); busy = false } } label: {
                Text("再试一次").font(.zy(16, .semibold)).foregroundStyle(Color.ground).opacity(busy ? 0 : 1)
                    .overlay { if busy { ProgressView().tint(Color.ground) } }
                    .padding(.horizontal, 24).frame(height: 44).background(Color.paper, in: .capsule)
            }.buttonStyle(Press()).disabled(busy) }
        }.padding(20).frame(maxWidth: .infinity)
    }
}
