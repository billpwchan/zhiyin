import SwiftUI

/// Where every song stands on the page, worked out beforehand. The page knows how long it is, a year is exactly where it
/// says, and whatever is between two fingers can stay there while the rest moves.
nonisolated struct Wall: Equatable, Sendable {
    struct Group: Identifiable, Equatable, Sendable { let id: String, title: String, year: String, songs: [Song] }
    struct Head: Identifiable, Equatable, Sendable { let id: String, title: String, year: String, count: Int, y: CGFloat }
    struct Spot: Identifiable, Equatable, Sendable { let song: Song, x: CGFloat, y: CGFloat; var id: String { song.v } }
    static let across = [1, 3, 5, 9]
    private(set) var heads: [Head] = [], spots: [Spot] = [], side: CGFloat = 0, row: CGFloat = 0, height: CGFloat = 0

    init() {}
    /// `line`: how tall a line of text of that size is for this listener.
    init(_ groups: [Group], density: Int, width: CGFloat, line: (CGFloat) -> CGFloat) {
        let n = Self.across[density], gap: CGFloat = [0, 10, 4, 2][density], down: CGFloat = [0, 16, 4, 2][density]
        side = ((width - gap * CGFloat(n - 1)) / CGFloat(n) * 3).rounded(.down) / 3
        row = density == 0 ? max(50, line(16.5) + 3 + line(14)) + 14 : density == 1 ? side + 8 + line(13.5) + line(12.5) : side
        let over: CGFloat = density == 3 ? 14 : 28, title = line(density == 3 ? 13 : 16), under: CGFloat = density == 3 ? 6 : 11
        var y: CGFloat = 0
        for g in groups where !g.songs.isEmpty {
            if g.title.isEmpty { y += 18 } else { heads.append(Head(id: g.id, title: g.title, year: g.year, count: g.songs.count, y: y + over)); y += over + title + under }
            for (i, s) in g.songs.enumerated() { spots.append(Spot(song: s, x: CGFloat(i % n) * (side + gap), y: y + CGFloat(i / n) * (row + down))) }
            y += CGFloat((g.songs.count - 1) / n + 1) * (row + down) - down
        }
        height = y
    }
    func heads(_ r: [ClosedRange<CGFloat>]) -> [Head] { heads.filter { h in r.contains { h.y > $0.lowerBound - 40 && h.y < $0.upperBound } } }
    func spots(_ r: [ClosedRange<CGFloat>]) -> [Spot] {
        var at = IndexSet()
        for r in r { at.insert(integersIn: first(r.lowerBound - row) ..< first(r.upperBound)) }
        return at.map { spots[$0] }
    }
    /// The first song at or under this line.
    private func first(_ y: CGFloat) -> Int {
        var a = 0, b = spots.count
        while a < b { let m = (a + b) / 2; if spots[m].y < y { a = m + 1 } else { b = m } }
        return a
    }
    func head(at y: CGFloat) -> Head? { heads.last { $0.y <= y } ?? heads.first }
    func near(_ x: CGFloat, _ y: CGFloat) -> Spot? {
        let i = first(y - row), some = spots[i ..< min(spots.count, i + Self.across.last! * 2)]
        return some.min { hypot($0.x + side / 2 - x, $0.y + row / 2 - y) < hypot($1.x + side / 2 - x, $1.y + row / 2 - y) } ?? spots.last
    }
    func y(of v: String) -> CGFloat? { spots.first { $0.id == v }?.y }
}

/// Where the page is, kept apart from it: only the wall draws itself again as it goes by.
@Observable private final class Look {
    static let step: CGFloat = 80
    var slot = 0
    var left: Int?                                      // the other end of a jump, drawn as well while it lasts
    @ObservationIgnored var y: CGFloat = 0
    @ObservationIgnored var tall: CGFloat = 800
    @ObservationIgnored var insets: CGFloat = 0
    @ObservationIgnored var aim: CGFloat?              // on its way there
    @ObservationIgnored var head: CGFloat = 0
    var ranges: [ClosedRange<CGFloat>] { [slot, left].compactMap(\.self).map { let a = CGFloat($0) * Self.step - head; return a - 420 ... a + tall + 500 } }
}

/// Every song they have liked, by the month they liked it, the way a photo library is: pinch for more or fewer at once.
struct MusicView: View {
    enum Order: String, CaseIterable { case time, artist, plays }

    @AppStorage("density") private var density = 1      // rows, 3 across, 5, 9
    @AppStorage("order") private var order = Order.time
    @State private var tongue = ""
    @State private var groups: [Wall.Group] = []
    @State private var flat: [Song] = []
    @State private var wall = Wall()
    @State private var long: CGFloat = 0                // the page's length: it changes at once, the songs take their time
    @State private var laid = 0                         // how often the songs have been laid out: only the last one may say how long the page is
    @State private var shift: CGFloat = 0               // what the page has jumped and the songs have not yet
    @State private var width: CGFloat = 0
    @State private var place = ScrollPosition(edge: .top)
    @State private var look = Look()
    @State private var year = ""                        // the one at the top of the screen
    @State private var spent = false                    // this pinch has made its step
    @State private var give: CGFloat = 1                // the page gives a little under two fingers
    @State private var grip = UnitPoint.top
    @State private var deep = false
    @State private var under = false
    @Environment(Way.self) private var way
    @Environment(\.dynamicTypeSize) private var letters
    private var shelf: Shelf { .shared }
    private var home: String { "music:\(tongue):\(order.rawValue)" }
    private static let glyphs: [Glyph] = [.grid1, .grid3, .grid5, .grid9]
    private static let tongues: [(String, LocalizedStringKey)] = [("", "全部"), ("cmn", "国语"), ("yue", "粤语"), ("ko", "韩语"), ("ja", "日语"), ("en", "英语"), ("instrumental", "纯音乐")]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                head.padding(.top, 14).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { look.head = $0 }
                Songs(wall: wall, density: density, look: look, play: play).offset(y: shift)
                    .frame(maxWidth: .infinity, alignment: .topLeading).frame(height: long, alignment: .topLeading).scaleEffect(give, anchor: grip).padding(.horizontal, 20)
            }.padding(.bottom, 26)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0; lay() }
        .aboveDock()
        .scrollIndicators(.hidden).scrollPosition($place)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in passed(y) }
        .onScrollGeometryChange(for: CGSize.self) { CGSize(width: $0.contentInsets.top + $0.contentInsets.bottom, height: $0.containerSize.height) } action: { look.insets = $1.width; look.tall = $1.height }
        .overlay(alignment: .top) { TopLine(name: String(localized: "我的音乐"), pushed: false, shown: under, songs: flat) }
        .overlay(alignment: .trailing) {
            if order == .time, years.count > 2 { Years(years: years, here: year) { jump($0) }.opacity(deep ? 1 : 0).allowsHitTesting(deep).animation(.easeOut(duration: 0.2), value: deep) }
        }
        .gesture(Pinch { m, at in pinched(m, at) })
        .onChange(of: way.again) { if way.tab == .music { withAnimation(.easeOut(duration: 0.35)) { place.scrollTo(edge: .top) } } }
        .onChange(of: letters) { lay() }
        .environment(\.home, home)
        .bare()
        .task(id: "\(shelf.version)#\(tongue)#\(order.rawValue)") { arrange() }
    }

    // MARK: the head

    @ViewBuilder private var head: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("我的音乐").h1().accessibilityAddTraits(.isHeader)
                    Text("\(flat.count) 首").font(.zy(14.5)).monospacedDigit().foregroundStyle(Color.ink2).contentTransition(.numericText()).animation(Move.quick, value: flat.count)
                }
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    Button { Bump.press(); Player.shared.play(Mix.ordered(flat), src: "station", home: home) } label: { GlyphView(.mix, 23, pen: 2).foregroundStyle(Color.ink).frame(width: 48, height: 48).background(Color.fill, in: .circle) }
                        .buttonStyle(Press(scale: 0.9)).disabled(flat.isEmpty).accessibilityLabel(Text("随机"))
                    PlayDisc(songs: flat, side: 60)
                }
            }.padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) { ForEach(shelf.lanes) { KindTile(lane: $0) } }.padding(.horizontal, 20)
            }.padding(.top, 22)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Self.tongues, id: \.0) { k, name in
                        Button { Bump.step(); tongue = k } label: {
                            Text(name).font(.zy(15, tongue == k ? .semibold : .regular)).foregroundStyle(tongue == k ? Color.ground : Color.ink2).padding(.horizontal, 14).frame(height: 36)
                                .background(Color.paper.opacity(tongue == k ? 1 : 0), in: .capsule).frame(height: 44).animation(Move.quick, value: tongue)
                        }.buttonStyle(Press())
                    }
                }.padding(.horizontal, 14)
            }.padding(.top, 22)
            controls.padding(.horizontal, 20).padding(.top, 2)
            if flat.isEmpty, shelf.stage == .ready { Text("这里还没有歌").font(.zy(16)).foregroundStyle(Color.ink2).padding(20) }
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Menu {
                Picker("排序", selection: $order) { Text("按时间").tag(Order.time); Text("按歌手").tag(Order.artist); Text("常听").tag(Order.plays) }
            } label: {
                HStack(spacing: 5) { Text(order == .time ? "按时间" : order == .artist ? "按歌手" : "常听").font(.zy(15.5, .medium)).lineLimit(1).fixedSize(); GlyphView(.down, 14, pen: 2.4) }.foregroundStyle(Color.ink).frame(height: 44).contentShape(.rect)
            }
            Spacer(minLength: 0)
            Button { step(density == 3 ? -3 : 1) } label: { GlyphView(Self.glyphs[density], 22).foregroundStyle(Color.ink).frame(width: 44, height: 44).contentShape(.rect) }
                .buttonStyle(Press(scale: 0.86)).padding(.trailing, -14).accessibilityLabel(Text("一行放几首")).accessibilityValue(Text(verbatim: "\(Wall.across[density])"))
        }
    }

    // MARK: the months

    private func play(_ s: Song) { if !Pinch.busy { Player.shared.play(flat, at: flat.firstIndex(of: s) ?? 0, home: home) } }

    private func arrange() {
        let songs = shelf.mine.filter { tongue.isEmpty || $0.g == tongue }
        switch order {
        case .time:
            var by: [(String, [Song])] = []
            for s in songs {
                let k = String((s.at ?? "").prefix(7))
                if by.last?.0 == k { by[by.count - 1].1.append(s) } else { by.append((k, [s])) }
            }
            groups = by.map { k, ss in Wall.Group(id: k, title: Day.date(k).map { $0.formatted(.dateTime.year().month(.wide)) } ?? "", year: String(k.prefix(4)), songs: ss) }
        case .artist:
            let by = Dictionary(grouping: songs, by: \.artist)
            let many = by.filter { $0.value.count > 1 }.sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }
            groups = many.map { Wall.Group(id: "a" + $0.key, title: $0.key, year: "", songs: $0.value) }
            let ones = songs.filter { by[$0.artist]!.count == 1 }
            if !ones.isEmpty { groups.append(Wall.Group(id: "ones", title: String(localized: "只喜欢过一首的歌手"), year: "", songs: ones)) }
        case .plays:
            groups = [Wall.Group(id: "plays", title: "", year: "", songs: songs.filter { $0.plays > 0 }.sorted { $0.plays > $1.plays })]
        }
        flat = groups.flatMap(\.songs)
        lay()
    }
    private func made(_ d: Int) -> Wall {
        Wall(groups, density: d, width: width - 40) { UIFont.systemFont(ofSize: min(UIFontMetrics.default.scaledValue(for: $0), $0 * 1.34)).lineHeight.rounded(.up) }
    }
    private func lay() {
        guard width > 0 else { return }
        let now = made(density)
        wall = now; long = now.height; laid += 1
        passed(look.y)
    }

    // MARK: getting around

    private var years: [String] { var out: [String] = []; for g in groups where out.last != g.year { out.append(g.year) }; return out }
    private func passed(_ y: CGFloat) {
        look.y = y
        let slot = Int((y / Look.step).rounded(.down))
        if slot != look.slot { look.slot = slot }
        if (y > 46) != under { under.toggle() }
        if (y > 330) != deep { deep.toggle() }
        let now = wall.head(at: y - look.head + 70)?.year ?? ""
        if now != year { year = now }
    }
    /// The page can go no further than this.
    private func within(_ y: CGFloat, _ long: CGFloat) -> CGFloat { max(0, min(y, look.head + long + 26 + look.insets - look.tall)) }
    private func jump(_ y: String) {
        guard let h = wall.heads.first(where: { $0.year == y }) else { return }
        let y = within(look.head + h.y - 56, long)
        // that year is drawn first, where nobody sees it, and only then does the page go there: a page that goes first is empty for a moment
        look.aim = y; look.left = Int((y / Look.step).rounded(.down)); year = h.year
        Task {
            try? await Task.sleep(for: .milliseconds(25))
            if look.aim == y { look.aim = nil; go(y) }
        }
    }
    private func go(_ y: CGFloat) {
        let was = look.slot
        look.left = was
        passed(y)
        Move.still { place.scrollTo(y: y) }
        Task { try? await Task.sleep(for: .milliseconds(120)); if look.left == was, look.aim == nil { look.left = nil } }
    }

    /// More or fewer in a line. The song between the fingers, or in the middle, stays where it is, and the others move round it.
    private func step(_ n: Int, _ at: CGPoint? = nil) {
        let d = min(3, max(0, density + n))
        guard d != density else { return }
        Bump.press()
        let next = made(d), y = (at?.y ?? look.tall / 2) + look.y - look.head
        var to = look.y
        if look.y > look.head - look.tall / 2, let s = wall.near((at?.x ?? width / 2) - 20, y), let then = next.y(of: s.id) { to = within(look.y + then - s.y, next.height) }
        let jump = to - look.y
        let n = laid + 1
        Move.still { long = max(long, next.height); shift = jump; laid = n }
        if abs(jump) > 0.5 { go(to) }
        withAnimation(.smooth(duration: 0.34)) { density = d; wall = next; shift = 0; give = 1 } completion: { if laid == n { long = next.height } }
    }
    private func pinched(_ m: CGFloat?, _ at: CGPoint) {
        guard let m else { spent = false; return withAnimation(.snappy(duration: 0.22)) { give = 1 } }
        guard !spent else { return }
        if m > 1.25 || m < 0.8 { spent = true; step(m > 1 ? -1 : 1, at) } else {
            if give == 1, long > 0 { grip = UnitPoint(x: at.x / max(1, width), y: (at.y + look.y - look.head) / long) }
            give = 1 + (m - 1) * 0.12
        }
    }
}

/// The part of the wall that can be seen, and a little more.
private struct Songs: View {
    let wall: Wall, density: Int, look: Look
    let play: (Song) -> Void
    var body: some View {
        let r = look.ranges
        ZStack(alignment: .topLeading) {
            ForEach(wall.heads(r)) { h in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(h.title).font(.zy(density == 3 ? 13 : 16, .semibold)).foregroundStyle(Color.ink)
                    if density < 3 { Text("\(h.count) 首").font(.zy(13)).monospacedDigit().foregroundStyle(Color.ink3) }
                }.fixedSize().accessibilityAddTraits(.isHeader).accessibilitySortPriority(-Double(h.y)).offset(y: h.y).transition(.opacity)
            }
            ForEach(wall.spots(r)) { s in
                Group {
                    if density == 0 { SongRow(song: s.song, mine: true) { play(s.song) }.frame(width: wall.side, height: wall.row) }
                    else { SongCard(song: s.song, side: wall.side, titled: density == 1) { play(s.song) }.frame(width: wall.side, height: wall.row, alignment: .top) }
                }.accessibilitySortPriority(-Double(s.y) - Double(s.x) / 1000).offset(x: s.x, y: s.y).transition(.opacity)
            }
        }
    }
}

/// Two fingers on a scrolling page: how far apart they went, and nil when they leave.
struct Pinch: UIGestureRecognizerRepresentable {
    /// A finger of a pinch lifts over some button, which then takes it for a press.
    static var busy: Bool { on || Date.now.timeIntervalSince(left) < 0.35 }
    private static var on = false, left = Date.distantPast
    let change: (CGFloat?, CGPoint) -> Void
    final class Beside: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { true }
    }
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Beside { Beside() }
    func makeUIGestureRecognizer(context: Context) -> UIPinchGestureRecognizer {
        let g = UIPinchGestureRecognizer()
        g.delegate = context.coordinator
        return g
    }
    func handleUIGestureRecognizerAction(_ g: UIPinchGestureRecognizer, context: Context) {
        switch g.state {
        case .began, .changed: Self.on = true; change(g.scale, context.converter.localLocation)
        case .ended, .cancelled, .failed: Self.on = false; Self.left = .now; change(nil, .zero)
        default: break
        }
    }
}

struct KindTile: View {
    let lane: Lane
    @Environment(Way.self) private var way
    var body: some View {
        Button { way.open(.kind(lane), grown: true) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Cover(Self.face(lane)?.c ?? "", 118, corner: 6).grows(.kind(lane), corner: 6)
                Text(lane.n).font(.zy(14.5, .medium)).foregroundStyle(Color.ink).lineLimit(1).padding(.top, 8)
                Text("\(Shelf.shared.laneCount[lane.k] ?? 0) 首").font(.zy(13)).monospacedDigit().foregroundStyle(Color.ink2).padding(.top, 1)
            }.frame(width: 118, alignment: .leading)
        }.buttonStyle(Press())
    }
    static func face(_ l: Lane) -> Song? {
        let own = Shelf.shared.own(in: l.k)
        return own.filter { $0.lanes.first == l.k && $0.isTrack }.max { $0.plays < $1.plays } ?? own.first
    }
}

/// The years down the side; a finger run along them turns the pages, and the year stands large beside it.
struct Years: View {
    let years: [String], here: String
    let go: (String) -> Void
    @State private var held: String?
    private static let line: CGFloat = 27
    var body: some View {
        VStack(spacing: 0) {
            ForEach(years, id: \.self) { y in
                let on = y == (held ?? here)
                Text("’" + y.suffix(2)).font(.system(size: 11, weight: on ? .bold : .medium)).monospacedDigit()
                    .foregroundStyle(on ? Color.ink : Color.ink3).scaleEffect(on && held != nil ? 1.35 : 1, anchor: .trailing).fixedSize().frame(width: 19, height: Self.line).padding(.leading, 13).padding(.trailing, 1)
            }
        }
        .contentShape(.rect)
        .overlay(alignment: .topTrailing) {
            if let h = held, let i = years.firstIndex(of: h) {
                Text(verbatim: h).contentTransition(.identity).font(.zy(34, .bold)).monospacedDigit().foregroundStyle(Color.ink).padding(.horizontal, 20).frame(height: 62).fixedSize()
                    .background(Color(white: 0.16), in: .rect(cornerRadius: 16)).shadow(color: .black.opacity(0.5), radius: 18, y: 8)
                    .offset(x: -52, y: CGFloat(i) * Self.line + Self.line / 2 - 31).transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .trailing))).allowsHitTesting(false)
            }
        }
        .animation(Move.quick, value: held)
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
            let y = years[min(years.count - 1, max(0, Int(g.location.y / Self.line)))]
            if y != held { held = y; Bump.step(); go(y) }
        }.onEnded { _ in held = nil })
        .accessibilityElement().accessibilityLabel(Text("年份")).accessibilityValue(here)
        .accessibilityAdjustableAction { d in
            guard let i = years.firstIndex(of: here) else { return }
            let j = d == .increment ? i + 1 : i - 1
            if years.indices.contains(j) { go(years[j]) }
        }
    }
}

struct KindView: View {
    let lane: Lane
    @Environment(\.plan) private var plan
    @State private var mixed: [Song] = []
    var body: some View {
        let shelf = Shelf.shared, own = shelf.own(in: lane.k), new = firsts(shelf.fresh(in: lane.k)), tall = min(plan.size.width, plan.size.height * 0.48), face = KindTile.face(lane)
        Page(name: lane.n, home: "kind:" + lane.k, pushed: true, cover: face?.c ?? "", tall: tall, songs: mixed) {
            Poster(cover: face?.c ?? "", tall: tall) {
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(lane.n).font(.zy(40, .bold)).tracking(-0.8).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6).accessibilityAddTraits(.isHeader)
                        Text(lane.w).font(.zy(14.5)).lineSpacing(2).foregroundStyle(.white.opacity(0.76)).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    PlayDisc(songs: mixed, side: 60)
                }
            }
        } content: {
            if !new.isEmpty {
                Shelve(title: "你还没听过的") { ForEach(new) { s in SongCard(song: s, side: 148) { Player.shared.play(new, at: new.firstIndex(of: s) ?? 0, home: "new:" + lane.k) } } }.padding(.top, -10)
            }
            Text("你的 \(own.count) 首").h2().padding(.horizontal, 20).padding(.top, 38).padding(.bottom, 6)
            SongList(songs: own, mine: true)
        }
        .onAppear { if mixed.isEmpty { mixed = Mix.kind(own, new) } }
    }
    private func firsts(_ s: [Song]) -> [Song] { var seen = Set<String>(); return Array(s.filter { seen.insert($0.artist).inserted }.prefix(14)) }
}
