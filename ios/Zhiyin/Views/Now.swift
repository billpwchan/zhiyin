import AVKit
import SwiftUI

/// The song playing, on the whole screen. The sleeve lights the room; words and what comes next take its place when asked.
struct NowView: View {
    enum Face { case sleeve, words, queue }
    @State private var face = Face.sleeve
    private var stage: Stage { .shared }
    @Environment(Way.self) private var way
    @Namespace private var space
    private var player: Player { .shared }

    var body: some View {
        GeometryReader { box in
            let wide = box.size.width - 48
            if let s = player.current {
                VStack(spacing: 0) {
                    Capsule().fill(Color.white.opacity(0.28)).frame(width: 38, height: 5).padding(.top, 8).padding(.bottom, 14)
                        .frame(maxWidth: .infinity).contentShape(.rect).onTapGesture { player.isOpen = false }.gesture(stage.hand(sideways: false))
                        .accessibilityElement().accessibilityLabel(Text("收起")).accessibilityAddTraits(.isButton)
                    switch face {
                    case .sleeve: sleeve(s, wide, box.size.height)
                    case .words, .queue: small(s, wide)
                    }
                    Controls(song: s).padding(.top, face == .sleeve ? 18 : 6)
                    feet.padding(.top, 10).padding(.bottom, 6)
                }
                .padding(.horizontal, 24)
            }
        }
        .background { Glow(strength: 1, whole: true) }
        .offset(y: stage.pull)
        .onChange(of: face) { stage.sideways = face == .sleeve }
    }

    // MARK: the sleeve

    @ViewBuilder private func sleeve(_ s: Song, _ wide: CGFloat, _ tall: CGFloat) -> some View {
        let side = min(wide, tall * 0.46)
        Spacer(minLength: 0)
        Sleeve(side: side).padding(.horizontal, -24)
        Spacer(minLength: 0)
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                SongTitle(song: s, size: 23, weight: .semibold, lines: 2)
                Credits(song: s, size: 16)
            }
            Spacer(minLength: 0)
            Heart(song: s, size: 27).padding(.trailing, -8)
        }.padding(.top, 20).contentShape(.rect).simultaneousGesture(stage.hand(sideways: true))
        if let why = s.why, !Shelf.shared.isLiked(s) {
            Text(why).font(.zy(14)).lineSpacing(3).foregroundStyle(Color.ink2).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10)
        }
        if s.why == nil || Shelf.shared.isLiked(s) {      // the line being sung; its place is kept while there is none
            let x = player.line.flatMap { player.words?.lines?[$0].x } ?? ""
            Button { withAnimation(.smooth(duration: 0.3)) { face = .words } } label: {
                Text(x.isEmpty ? " " : x).font(.zy(15)).foregroundStyle(Color.ink2).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentTransition(.opacity)
            }.buttonStyle(Press()).padding(.top, 10).animation(.easeOut(duration: 0.2), value: x).disabled(x.isEmpty).accessibilityHidden(x.isEmpty)
        }
    }

    @ViewBuilder private func small(_ s: Song, _ wide: CGFloat) -> some View {
        let video = player.needsWindow
        HStack(alignment: video ? .top : .center, spacing: 14) {
            Art(song: s, side: video ? 200 : 60)
            VStack(alignment: .leading, spacing: 3) {
                SongTitle(song: s, size: 18, weight: .semibold, lines: video ? 3 : 1)
                Credits(song: s, size: 14)
                if video { Heart(song: s, size: 24).padding(.leading, -10) }
            }
            Spacer(minLength: 0)
            if !video { Heart(song: s, size: 24).padding(.trailing, -10) }
        }.contentShape(.rect).simultaneousGesture(stage.hand(sideways: false))
        if face == .words { WordsView().padding(.horizontal, -24) } else { QueueView().padding(.horizontal, -24) }
    }

    private var feet: some View {
        HStack {
            foot(.words, .words, "歌词")
            Spacer()
            if player.source == .apple { Route().frame(width: 48, height: 44).accessibilityLabel(Text("播放到别的设备")) }
            else if let s = player.current {
                Button { UIApplication.shared.open(URL(string: "https://music.youtube.com/watch?v=\(s.v)")!) } label: {
                    HStack(spacing: 6) { GlyphView(.out, 16); Text(verbatim: "YouTube").font(.zy(13)) }.foregroundStyle(Color.ink3).frame(height: 44)
                }.buttonStyle(Press()).accessibilityLabel(Text("在 YouTube Music 里打开"))
            }
            Spacer()
            foot(.queue, .list, "接下来")
        }
    }
    private func foot(_ f: Face, _ g: Glyph, _ name: LocalizedStringKey) -> some View {
        Button { Bump.step(); withAnimation(.smooth(duration: 0.3)) { face = face == f ? .sleeve : f } } label: {
            GlyphView(g, 24).foregroundStyle(face == f ? Color.ground : Color.ink2).frame(width: 40, height: 40)
                .background(face == f ? Color.ink : .clear, in: .rect(cornerRadius: 9)).frame(width: 48, height: 44)
        }.buttonStyle(Press()).accessibilityLabel(Text(name)).accessibilityAddTraits(face == f ? .isSelected : [])
    }
}

struct Credits: View {
    let song: Song, size: CGFloat
    @Environment(Way.self) private var way
    var body: some View {
        Menu {
            ForEach(song.a, id: \.self) { a in Button(a.name) { way.open(.artist(id: a.id, name: a.name)) } }
            if let al = song.al, let id = al.id { Button("专辑：\(al.name)") { way.open(.album(id: id, name: al.name)) } }
        } label: {
            Text(song.artists + (song.al.map { $0.name == song.name ? "" : Say.comma + $0.name } ?? "")).font(.zy(size)).foregroundStyle(Color.ink2).lineLimit(1)
        }.buttonStyle(Press())
    }
}

/// Where YouTube's window belongs, on the sleeve in the bar or on the one in the big player, and the finger on either.
@Observable
final class Stage {
    static let shared = Stage()
    var bar = CGRect.zero
    var page = CGRect.zero
    var pull: CGFloat = 0                    // how far down the big player has been drawn
    var swipe: CGFloat = 0                   // how far the sleeve has been pushed aside
    var sideways = true                      // the sleeve is there to push
    @ObservationIgnored private var axis: Axis?
    @ObservationIgnored private let player = Player.shared

    /// Down puts the player away; sideways is the song before or after.
    func hand(sideways: Bool) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global).onChanged { [self] g in
            let t = g.translation
            if axis == nil { axis = abs(t.width) > abs(t.height) ? .horizontal : .vertical }
            if axis == .vertical { pull = max(0, t.height) } else if sideways {
                let end = t.width > 0 ? player.index == 0 : player.upcoming.isEmpty
                swipe = end ? t.width * 0.25 : t.width
            }
        }.onEnded { [self] g in
            let went = g.predictedEndTranslation, w = page.width + 48
            axis = nil
            if pull > 0 {
                let away = g.translation.height > 140 || went.height > 420
                withAnimation(.snappy(duration: 0.34, extraBounce: 0)) { if away { player.isOpen = false }; pull = 0 }
            } else if swipe != 0 {
                guard abs(went.width) > w * 0.45, went.width < 0 ? !player.upcoming.isEmpty : player.index > 0 else { return withAnimation(.snappy(duration: 0.25)) { swipe = 0 } }
                withAnimation(.snappy(duration: 0.24)) { swipe = went.width < 0 ? -w : w } completion: { [self] in
                    if went.width < 0 { player.next() } else { player.jump(to: player.index - 1) }
                    swipe = 0
                }
            }
        }
    }

    /// The same finger on the bar.
    func barHand() -> some Gesture {
        DragGesture(minimumDistance: 14).onEnded { [self] g in
            let t = g.translation
            if t.height < -24, abs(t.height) > abs(t.width) { player.isOpen = true } else if t.width < -50 { player.next() } else if t.width > 50 { player.previous() }
        }
    }
}

/// The song's picture, and the place where YouTube's window goes while YouTube plays.
struct Art: View {
    let song: Song, side: CGFloat
    var corner: CGFloat = 5
    var small = false
    var body: some View {
        Cover(song, side, corner: corner).onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { r in
            if small { Stage.shared.bar = r } else { Stage.shared.page = r }
        }
    }
}

/// YouTube's one window. It never leaves the screen's tree, or the song would stop; it moves between its two places.
struct Window: View {
    private var player: Player { .shared }
    var body: some View {
        if player.source == .youtube, player.started {
            GeometryReader { box in
                let o = box.frame(in: .global).origin, r = player.isOpen ? Stage.shared.page : Stage.shared.bar
                Hosted(view: player.youtube.view).clipShape(.rect(cornerRadius: 4))
                    .frame(width: max(200, r.width), height: max(200, r.height)).position(x: r.midX - o.x, y: r.midY - o.y)
                    .opacity(player.video ? 1 : 0).animation(.easeOut(duration: 0.2), value: player.video)
                    .allowsHitTesting(player.video)      // an advert's own buttons have to work
                    .simultaneousGesture(Stage.shared.hand(sideways: Stage.shared.sideways), including: player.isOpen ? .all : .none)
                    .simultaneousGesture(Stage.shared.barHand(), including: player.isOpen ? .none : .all)
            }
        }
    }
}

/// The sleeve follows a finger to the one before or after.
struct Sleeve: View {
    let side: CGFloat
    private var player: Player { .shared }
    var body: some View {
        let stage = Stage.shared
        GeometryReader { box in
            let step = side + 48, i = player.index
            ZStack {
                ForEach([i - 1, i, i + 1].filter { player.queue.indices.contains($0) }, id: \.self) { k in
                    Group { if k == i { Art(song: player.queue[k], side: side) } else { Cover(player.queue[k], side, corner: 5) } }
                        .shadow(color: .black.opacity(0.35), radius: 22, y: 12)
                        .scaleEffect(k == i && !player.playing ? 0.94 : 1).animation(.smooth(duration: 0.3), value: player.playing)
                        .offset(x: CGFloat(k - i) * step + stage.swipe)
                }
            }.frame(width: box.size.width, height: box.size.height)
        }
        .frame(height: side).contentShape(.rect).gesture(stage.hand(sideways: true))
        .accessibilityHidden(true)
    }
}

struct Controls: View {
    let song: Song
    private var player: Player { .shared }
    var body: some View {
        VStack(spacing: 0) {
            Seek()
            HStack(spacing: 0) {
                Button { player.refuse() } label: { GlyphView(.no, 24).foregroundStyle(Color.ink2).frame(width: 48, height: 56) }.accessibilityLabel(Text("不想听这首"))
                Spacer()
                Button { Bump.press(); player.previous() } label: { GlyphView(.prev, 30).frame(width: 56, height: 56) }.accessibilityLabel(Text("上一首"))
                Spacer()
                Button { Bump.press(); player.toggle() } label: {
                    GlyphView(player.playing ? .pause : .play, 30).foregroundStyle(Color.ground).frame(width: 70, height: 70).background(Color.paper, in: .circle)
                }.accessibilityLabel(player.playing ? Text("暂停") : Text("播放"))
                Spacer()
                Button { Bump.press(); player.next() } label: { GlyphView(.next, 30).frame(width: 56, height: 56) }.accessibilityLabel(Text("下一首"))
                Spacer()
                Menu {
                    Picker("播放到", selection: Binding(get: { player.source }, set: { s in Task { await player.choose(s) } })) {
                        Text(verbatim: "Apple Music").tag(Source.apple); Text(verbatim: "YouTube").tag(Source.youtube)
                    }
                    ShareLink(item: URL(string: "https://music.youtube.com/watch?v=\(song.v)")!) { Label("分享这首", systemImage: "square.and.arrow.up") }
                } label: { GlyphView(.more, 24).foregroundStyle(Color.ink2).frame(width: 48, height: 56).contentShape(.rect) }.accessibilityLabel(Text("更多"))
            }.foregroundStyle(Color.ink).buttonStyle(Press(scale: 0.9)).padding(.horizontal, -12).padding(.top, 2)
        }
    }
}

struct Seek: View {
    @State private var held: Double?
    private var player: Player { .shared }
    var body: some View {
        let d = max(player.length, 1), t = held ?? player.elapsed
        VStack(spacing: 7) {
            GeometryReader { box in
                let w = box.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.18))
                    Capsule().fill(Color.white.opacity(held == nil ? 0.85 : 1)).frame(width: max(4, w * min(1, t / d)))
                }
                .frame(height: held == nil ? 4 : 9).frame(maxHeight: .infinity)
                .animation(.easeOut(duration: 0.14), value: held == nil)
                .contentShape(.rect)
                .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { g in held = d * min(1, max(0, g.location.x / w)) }
                    .onEnded { _ in if let h = held { player.seek(h) }; held = nil })
            }.frame(height: 26)
            HStack { Text(clock(t)); Spacer(); Text(clock(d > 1 ? d : 0)) }.font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.ink3).padding(.top, -10)
        }
        .accessibilityElement().accessibilityLabel(Text("进度")).accessibilityValue(Text(verbatim: "\(clock(t)) / \(clock(d))"))
        .accessibilityAdjustableAction { player.seek(min(d, max(0, player.elapsed + ($0 == .increment ? 10 : -10)))) }
    }
}

struct WordsView: View {
    @State private var free = Date.distantPast        // a hand on the words: they stop following for a while
    private var player: Player { .shared }
    var body: some View {
        let lines = player.words?.lines ?? [], timed = player.words?.timed ?? false, at = player.line
        ScrollViewReader { to in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(l.x.isEmpty ? "♪" : l.x).font(.zy(25, .semibold)).lineSpacing(2)
                            if let tr = l.tr, !tr.isEmpty { Text(tr).font(.zy(15.5)) }
                        }
                        .foregroundStyle(timed ? Color.white.opacity(i == at ? 1 : 0.36) : Color.ink2)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, timed ? 9 : 5).padding(.horizontal, 24)
                        .contentShape(.rect).id(i)
                        .onTapGesture { if timed { free = .distantPast; player.seek(l.t) } }
                        .animation(.easeOut(duration: 0.25), value: at == i)
                    }
                    if player.words != nil, lines.isEmpty { Text("这首没有找到歌词").font(.zy(16)).foregroundStyle(Color.ink3).padding(24) }
                }.padding(.top, 30).padding(.bottom, 180)
            }
            .scrollIndicators(.hidden)
            .mask { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.07), .init(color: .black, location: 0.86), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
            .onScrollPhaseChange { _, p in if p == .interacting { free = .now.addingTimeInterval(4) } }
            .onChange(of: at, initial: true) { old, new in
                guard let new, Date.now > free else { return }
                if old == new { to.scrollTo(new, anchor: UnitPoint(x: 0, y: 0.28)) } else { withAnimation(.smooth(duration: 0.45)) { to.scrollTo(new, anchor: UnitPoint(x: 0, y: 0.28)) } }
            }
        }
    }
}

struct QueueView: View {
    private var player: Player { .shared }
    var body: some View {
        List {
            ForEach(Array(player.upcoming.prefix(60).enumerated()), id: \.element.v) { i, s in
                Button { player.jump(to: player.index + 1 + i) } label: {
                    HStack(spacing: 12) {
                        Cover(s, 44)
                        VStack(alignment: .leading, spacing: 2) { SongTitle(song: s, size: 15.5); Text(s.artists).font(.zy(13)).foregroundStyle(Color.ink2).lineLimit(1) }
                        Spacer(minLength: 0)
                    }.contentShape(.rect)
                }.buttonStyle(.plain)
                .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 6, leading: 24, bottom: 6, trailing: 18))
            }
            .onMove { player.move($0, $1) }.onDelete { player.drop($0) }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).scrollIndicators(.hidden).environment(\.defaultMinListRowHeight, 0)
        .padding(.top, 12)
        .mask { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.05), .init(color: .black, location: 0.9), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
    }
}

struct Route: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white.withAlphaComponent(0.62); v.activeTintColor = .white; v.prioritizesVideoDevices = false
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
}

/// The sleeve's own light: over the whole of the player, or rising from the bottom of a page.
struct Glow: View {
    let strength: Double
    var whole = false
    @State private var light: UIImage?
    var body: some View {
        let c = Player.shared.current?.c ?? ""
        ZStack {
            Color.ground
            if let light {
                Image(uiImage: light).resizable().interpolation(.high).id(c).transition(.opacity)
                    .overlay(Color.black.opacity(whole ? 0.36 : 0.45)).opacity(strength)
                    .mask { if whole { Color.black } else { LinearGradient(colors: [.clear, .black], startPoint: UnitPoint(x: 0.5, y: 0.25), endPoint: .bottom) } }
            }
        }
        .ignoresSafeArea().accessibilityHidden(true)
        .task(id: c) {
            guard !c.isEmpty, let i = await Covers.shared.image(c, 160), let g = await Covers.glow(i), !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.8)) { light = g }
        }
    }
}
