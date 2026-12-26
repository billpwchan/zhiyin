import SwiftUI

/// Every song they have liked, by the month they liked it, the way a photo library is: pinch for more or fewer at once.
struct MusicView: View {
    enum Order: String, CaseIterable { case time, artist, plays }
    struct Group: Identifiable { let id: String, title: String, year: String, songs: [Song] }

    @AppStorage("density") private var density = 1      // rows, 3 across, 5, 9
    @AppStorage("order") private var order = Order.time
    @State private var tongue = ""
    @State private var groups: [Group] = []
    @State private var flat: [Song] = []
    @State private var seen: String?                    // the group at the top of the screen
    @State private var spent = false                    // this pinch has made its step
    @State private var give: CGFloat = 1                // the page gives a little under two fingers
    @State private var deep = false
    @State private var under = false
    @Environment(Way.self) private var way
    private var shelf: Shelf { .shared }
    private static let across = [1, 3, 5, 9]
    private static let glyphs: [Glyph] = [.grid1, .grid3, .grid5, .grid9]
    private static let tongues: [(String, LocalizedStringKey)] = [("", "全部"), ("cmn", "国语"), ("yue", "粤语"), ("ko", "韩语"), ("ja", "日语"), ("en", "英语"), ("instrumental", "纯音乐")]

    var body: some View {
        GeometryReader { box in
            ScrollViewReader { to in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        head.padding(.top, 14).id("top")
                        ForEach(groups) { g in section(g, box.size.width).id(g.id) }
                    }
                    .scrollTargetLayout().padding(.bottom, 26)
                    .scaleEffect(give, anchor: .top)
                }
                .aboveBar()
                .scrollIndicators(.hidden)
                .scrollPosition(id: $seen, anchor: .top)
                .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 8 } action: { under = $1 }
                .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 330 } action: { deep = $1 }
                .overlay(alignment: .top) { Fade(on: under) }
                .overlay(alignment: .trailing) {
                    if order == .time, years.count > 2 { Years(years: years, here: year) { y in jump(y, to) }.opacity(deep ? 1 : 0).allowsHitTesting(deep).animation(.easeOut(duration: 0.2), value: deep) }
                }
                .gesture(Pinch { m in pinched(m, to) })
                .onChange(of: way.again) { if way.tab == .music { withAnimation(.easeOut(duration: 0.35)) { to.scrollTo("top", anchor: .top) } } }
            }
        }
        .bare()
        .task(id: "\(shelf.version)#\(tongue)#\(order.rawValue)") { arrange() }
    }

    // MARK: the head

    @ViewBuilder private var head: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("我的音乐").h1()
                Text("\(flat.count) 首").font(.zy(15)).monospacedDigit().foregroundStyle(Color.ink3)
            }.padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) { ForEach(shelf.lanes) { KindTile(lane: $0) } }.padding(.horizontal, 20)
            }.padding(.top, 18)
            ViewThatFits(in: .horizontal) { controls(false); controls(true) }.padding(.horizontal, 20).padding(.top, 24)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Self.tongues, id: \.0) { k, name in
                        Button { Bump.step(); tongue = k } label: {
                            Text(name).font(.zy(14.5)).foregroundStyle(tongue == k ? Color.ink : Color.ink2).padding(.horizontal, 13).frame(height: 36)
                                .background(tongue == k ? Color.fill : .clear, in: .rect(cornerRadius: 8))
                        }.buttonStyle(Press())
                    }
                }.padding(.horizontal, 14)
            }.padding(.top, 12)
            if flat.isEmpty, shelf.stage == .ready { Text("这里还没有歌").font(.zy(16)).foregroundStyle(Color.ink2).padding(20) }
        }
    }

    private func controls(_ tight: Bool) -> some View {
        HStack(spacing: 10) {
            MainButton(title: "播放", glyph: .play) { Player.shared.play(flat, src: "station") }
            MainButton(title: "随机", glyph: .mix, strong: false, bare: tight) { Player.shared.play(Mix.ordered(flat), src: "station") }
            Spacer(minLength: 0)
            Menu {
                Picker("排序", selection: $order) { Text("按时间").tag(Order.time); Text("按歌手").tag(Order.artist); Text("常听").tag(Order.plays) }
            } label: {
                HStack(spacing: 3) { Text(order == .time ? "按时间" : order == .artist ? "按歌手" : "常听").font(.zy(15)).lineLimit(1).fixedSize(); GlyphView(.down, 14, pen: 2.2) }.foregroundStyle(Color.ink2).frame(height: 44)
            }
            Button { step(density == 3 ? -3 : 1) } label: { GlyphView(Self.glyphs[density], 22).foregroundStyle(Color.ink2).frame(width: 40, height: 44).contentShape(.rect) }
                .buttonStyle(Press()).padding(.trailing, -8).accessibilityLabel(Text("一行放几首"))
        }
    }

    // MARK: the months

    @ViewBuilder private func section(_ g: Group, _ width: CGFloat) -> some View {
        let n = Self.across[density], gap: CGFloat = [0, 10, 4, 2][density], room = width - 20 - (order == .time ? 34 : 20)
        let side = ((room - gap * CGFloat(n - 1)) / CGFloat(n)).rounded(.down)
        VStack(alignment: .leading, spacing: 0) {
            if !g.title.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(g.title).font(.zy(density == 3 ? 13 : 16, .semibold)).foregroundStyle(Color.ink)
                    if density < 3 { Text("\(g.songs.count) 首").font(.zy(13)).monospacedDigit().foregroundStyle(Color.ink3) }
                }.padding(.top, density == 3 ? 14 : 28).padding(.bottom, density == 3 ? 6 : 11)
            } else { Color.clear.frame(height: 18) }
            if density == 0 {
                ForEach(g.songs) { s in SongRow(song: s) { play(s) } }.padding(.trailing, order == .time ? 34 : 20)      // the years need their column
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: gap, alignment: .top), count: n), alignment: .leading, spacing: density == 1 ? 16 : gap) {
                    ForEach(g.songs) { s in SongCard(song: s, side: side, titled: density == 1) { play(s) } }
                }
            }
        }.padding(.leading, 20)
    }
    private func play(_ s: Song) { if !Pinch.busy { Player.shared.play(flat, at: flat.firstIndex(of: s) ?? 0) } }

    private func arrange() {
        let songs = shelf.mine.filter { tongue.isEmpty || $0.g == tongue }
        switch order {
        case .time:
            var by: [(String, [Song])] = []
            for s in songs {
                let k = String((s.at ?? "").prefix(7))
                if by.last?.0 == k { by[by.count - 1].1.append(s) } else { by.append((k, [s])) }
            }
            groups = by.map { k, ss in Group(id: k, title: Day.date(k).map { $0.formatted(.dateTime.year().month(.wide)) } ?? "", year: String(k.prefix(4)), songs: ss) }
        case .artist:
            let by = Dictionary(grouping: songs, by: \.artist)
            let many = by.filter { $0.value.count > 1 }.sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }
            groups = many.map { Group(id: "a" + $0.key, title: $0.key, year: "", songs: $0.value) }
            let ones = songs.filter { by[$0.artist]!.count == 1 }
            if !ones.isEmpty { groups.append(Group(id: "ones", title: String(localized: "只喜欢过一首的歌手"), year: "", songs: ones)) }
        case .plays:
            groups = [Group(id: "plays", title: "", year: "", songs: songs.filter { $0.plays > 0 }.sorted { $0.plays > $1.plays })]
        }
        flat = groups.flatMap(\.songs)
    }

    // MARK: getting around

    private var years: [String] { var out: [String] = []; for g in groups where out.last != g.year { out.append(g.year) }; return out }
    private var year: String { groups.first { $0.id == seen }?.year ?? years.first ?? "" }
    private func jump(_ y: String, _ to: ScrollViewProxy) { if let g = groups.first(where: { $0.year == y }) { to.scrollTo(g.id, anchor: UnitPoint(x: 0, y: 0.06)) } }

    private func step(_ n: Int, _ to: ScrollViewProxy? = nil) {
        let d = min(3, max(0, density + n))
        guard d != density else { return }
        Bump.press()
        let at = seen
        withAnimation(.smooth(duration: 0.28)) { density = d }
        if let at, at != "top", let to { Task { try? await Task.sleep(for: .milliseconds(20)); to.scrollTo(at, anchor: UnitPoint(x: 0, y: 0.06)) } }
    }
    private func pinched(_ m: CGFloat?, _ to: ScrollViewProxy) {
        guard let m else { spent = false; return withAnimation(.snappy(duration: 0.22)) { give = 1 } }
        guard !spent else { return }
        if m > 1.25 || m < 0.8 { spent = true; withAnimation(.smooth(duration: 0.28)) { give = 1 }; step(m > 1 ? -1 : 1, to) } else { give = 1 + (m - 1) * 0.12 }
    }
}

/// Two fingers on a scrolling page: how far apart they went, and nil when they leave.
struct Pinch: UIGestureRecognizerRepresentable {
    /// A finger of a pinch lifts over some button, which then takes it for a press.
    static var busy: Bool { on || Date.now.timeIntervalSince(left) < 0.35 }
    private static var on = false, left = Date.distantPast
    let change: (CGFloat?) -> Void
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
        case .began, .changed: Self.on = true; change(g.scale)
        case .ended, .cancelled, .failed: Self.on = false; Self.left = .now; change(nil)
        default: break
        }
    }
}

struct KindTile: View {
    let lane: Lane
    @Environment(Way.self) private var way
    var body: some View {
        let own = Shelf.shared.own(in: lane.k)
        let face = own.filter { $0.lanes.first == lane.k && $0.isTrack }.max { $0.plays < $1.plays } ?? own.first
        Button { way.open(.kind(lane)) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Cover(face?.c ?? "", 104)
                Text(lane.n).font(.zy(14)).foregroundStyle(Color.ink).lineLimit(1).padding(.top, 7)
                Text("\(Shelf.shared.laneCount[lane.k] ?? 0) 首").font(.zy(12.5)).monospacedDigit().foregroundStyle(Color.ink3)
            }.frame(width: 104, alignment: .leading)
        }.buttonStyle(Press())
    }
}

/// The years down the side; a finger run along them turns the pages.
struct Years: View {
    let years: [String], here: String
    let go: (String) -> Void
    @State private var held: String?
    var body: some View {
        VStack(spacing: 0) {
            ForEach(years, id: \.self) { y in
                Text(held == nil ? "’" + y.suffix(2) : String(y)).font(.system(size: 11, weight: y == (held ?? here) ? .semibold : .regular)).monospacedDigit()
                    .foregroundStyle(y == (held ?? here) ? Color.ink : Color.ink3).frame(width: 34, height: 26)
            }
        }
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
            let y = years[min(years.count - 1, max(0, Int(g.location.y / 26)))]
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
    var body: some View {
        let shelf = Shelf.shared, own = shelf.own(in: lane.k), new = firsts(shelf.fresh(in: lane.k))
        Page(pushed: true) {
            VStack(alignment: .leading, spacing: 0) {
                Text(lane.n).h1()
                Text(lane.w).font(.zy(15)).foregroundStyle(Color.ink2).padding(.top, 6)
                MainButton(title: "播放", glyph: .play) { Player.shared.play(Mix.kind(own, new), src: "station") }.padding(.top, 18)
            }.padding(.horizontal, 20)
            if !new.isEmpty {
                Shelve(title: "你还没听过的") { ForEach(new) { s in SongCard(song: s, side: 136) { Player.shared.play(new, at: new.firstIndex(of: s) ?? 0) } } }
            }
            Text("你的 \(own.count) 首").h2().padding(.horizontal, 20).padding(.top, 38).padding(.bottom, 6)
            SongList(songs: own)
        }
    }
    private func firsts(_ s: [Song]) -> [Song] { var seen = Set<String>(); return Array(s.filter { seen.insert($0.artist).inserted }.prefix(14)) }
}
