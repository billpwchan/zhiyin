import AVKit
import SwiftUI

/// The song playing, on the whole screen. Its sleeve lights the room; the words, or what comes next, take the room when asked.
struct NowView: View {
    let plan: Plan
    private static let alone = UserDefaults.standard.object(forKey: "zy.alone") as? Double ?? Double(UserDefaults.standard.string(forKey: "zy.alone") ?? "") ?? 30
    private var stage: Stage { .shared }
    private var player: Player { .shared }
    @State private var foot: CGFloat = 290

    var body: some View {
        let sleeve = stage.face == .sleeve
        if let s = player.current {
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    Capsule().fill(.white.opacity(0.3)).frame(width: 36, height: 5).padding(.top, 7).frame(maxWidth: .infinity).frame(height: 26, alignment: .top)
                        .contentShape(.rect).onTapGesture { player.isOpen = false }.held(.page)
                        .accessibilityElement().accessibilityLabel(Text("收起")).accessibilityAddTraits(.isButton).accessibilityAction { player.isOpen = false }
                    if sleeve {
                        Color.clear.frame(maxHeight: .infinity).contentShape(.rect).held(.sleeve)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("now")) } action: { r in
                                let side = min(r.width - 48, r.height - 8), at = CGRect(x: r.midX - side / 2, y: r.midY - side / 2, width: side, height: side)
                                if stage.room.width == 0 { stage.room = at } else if at != stage.room { withAnimation(Move.step) { stage.room = at } }
                            }
                        Titles(song: s).transition(.turn)
                    } else {
                        Beside(song: s).transition(.turn)
                        ZStack { if stage.face == .words { WordsView().transition(.turn) } else { QueueView().transition(.turn) } }.frame(maxHeight: .infinity).transition(.turn)
                    }
                }
                .padding(.top, plan.safe.top).padding(.bottom, stage.quiet && !sleeve ? plan.safe.bottom : foot)
                VStack(spacing: 0) {
                    Seek().padding(.horizontal, 24).padding(.top, 6).opacity(player.source == .music ? 0 : 1).allowsHitTesting(player.source != .music).accessibilityHidden(player.source == .music)
                    Controls(song: s).padding(.horizontal, 12)
                    Feet().padding(.horizontal, 16).padding(.top, 8).padding(.bottom, max(8, plan.safe.bottom - 8))
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { foot = $0 }
                .opacity(stage.quiet ? 0 : 1).offset(y: stage.quiet ? 50 : 0).allowsHitTesting(!stage.quiet)
            }
            .animation(Move.stage, value: stage.quiet)
            .overlay(alignment: .top) { Note().padding(.top, plan.safe.top + 4) }
            .background { Glow(moving: player.isOpen).overlay { Color.black.opacity(stage.quiet && sleeve ? 0.6 : 0).ignoresSafeArea().animation(.easeInOut(duration: 1.2), value: stage.quiet) } }
            .simultaneousGesture(TapGesture().onEnded { stage.wake() })
            // the song sounds as long as the screen is on, so the screen may stay on for hours: left alone it goes down to the sleeve and
            // the line being sung, easy on the eyes and on the battery
            .task(id: "\(stage.touched)#\(player.sounding)#\(sleeve)#\(player.isOpen)") {
                guard sleeve else { return }
                guard player.sounding, player.isOpen, !UIAccessibility.isVoiceOverRunning else { stage.quiet = false; return }
                try? await Task.sleep(for: .seconds(Self.alone))
                if !Task.isCancelled { stage.quiet = true }
            }
            .persistentSystemOverlays(stage.quiet ? .hidden : .automatic)
            .coordinateSpace(.named("now"))
        }
    }
}

/// Something that just happened, while the whole-screen player hides the dock that would say it.
private struct Note: View {
    @State private var shown: Player.Notice?
    var body: some View {
        ZStack {
            if let n = shown {
                ZStack {
                    HStack(spacing: 14) {
                        Text(n.text).font(.zy(14)).lineSpacing(-1).foregroundStyle(Color.ink).lineLimit(2).truncationMode(.middle).minimumScaleFactor(0.9)
                        if let undo = n.undo { Button { Bump.press(); undo(); shown = nil } label: { Text(n.label).font(.zy(14, .semibold)).foregroundStyle(Color.amber).lineLimit(1).fixedSize().frame(height: 44) } }
                    }.id(n.id).transition(.turn)
                }
                .padding(.horizontal, 18).frame(height: 46).background(Color(white: 0.09), in: .capsule).padding(.horizontal, 20)
                .transition(.offset(y: -70).combined(with: .opacity))
            }
        }
        .animation(Move.step, value: shown?.id)
        .onChange(of: Player.shared.notice) { _, n in
            guard Player.shared.isOpen || n == nil else { return }
            shown = n
            guard let n else { return }
            Task { try? await Task.sleep(for: .seconds(n.stays)); if shown == n { shown = nil } }
        }
    }
}

/// The name, whose it is, and one line under them: why it was chosen, or what is being sung.
private struct Titles: View {
    let song: Song
    private var player: Player { .shared }
    private var stage: Stage { .shared }
    var body: some View {
        let mine = Shelf.shared.isLiked(song), why = mine ? nil : song.why
        let line = player.line.flatMap { player.words?.lines?[$0].x } ?? ""
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 6) {
                ZStack(alignment: .leading) {
                    VStack(alignment: .leading, spacing: 3) {
                        Running { SongTitle(song: song, size: 23, weight: .semibold) }
                        Credits(song: song, size: 16.5)
                    }.id(song.v).transition(.turn)
                }.frame(maxWidth: .infinity, alignment: .leading).animation(Move.quick, value: song.v)
                More(song: song).padding(.trailing, -10).opacity(stage.quiet ? 0 : 1)
            }
            Group {
                if let why { Text(why).lineLimit(2).lineSpacing(2) } else {
                    Button { stage.show(.words) } label: { Text(line.isEmpty ? " " : line).lineLimit(1).id(line).transition(.opacity).frame(maxWidth: .infinity, alignment: .leading) }
                        .buttonStyle(Press()).animation(Move.quick, value: line).disabled(line.isEmpty).accessibilityHidden(line.isEmpty)
                }
            }
            .font(.zy(14.5)).foregroundStyle(Color.ink2).frame(maxWidth: .infinity, alignment: .leading).frame(height: 40, alignment: .top).padding(.top, 9)
        }
        .padding(.top, 8).padding(.horizontal, 24).contentShape(.rect).held(.sleeve, beside: true)
    }
}

/// The same beside a small sleeve, over the words or the queue.
private struct Beside: View {
    let song: Song
    private var player: Player { .shared }
    private var stage: Stage { .shared }
    var body: some View {
        let video = player.source == .youtube && player.started, side: CGFloat = video ? 200 : 64
        HStack(spacing: video ? 18 : 14) {
            Color.clear.frame(width: side, height: side)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("now")) } action: { r in
                    if stage.spot.width == 0 { stage.spot = r } else if r != stage.spot { withAnimation(Move.stage) { stage.spot = r } }
                }
            ZStack(alignment: .leading) {
                VStack(alignment: .leading, spacing: 4) {
                    SongTitle(song: song, size: 18, weight: .semibold, lines: video ? 3 : 1)
                    Credits(song: song, size: 14.5)
                    if video { More(song: song).padding(.leading, -11).padding(.top, 4) }
                }.id(song.v).transition(.turn)
            }.frame(maxWidth: .infinity, alignment: .leading).animation(Move.quick, value: song.v)
            if !video { More(song: song).padding(.trailing, -10) }
        }
        .frame(height: side).padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 8)
        .contentShape(.rect).held(.page, beside: true)
    }
}

/// A line too long for its place moves along once it has been read, and comes back.
struct Running<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var need: CGFloat = 0
    @State private var have: CGFloat = 0
    @State private var gone = false
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let over = max(0, need - have)
        content.lineLimit(1).fixedSize().onGeometryChange(for: CGFloat.self) { $0.size.width } action: { need = $0 }
            .offset(x: gone ? -over - 12 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { have = $0 }
            .clipped()
            .mask { LinearGradient(stops: [.init(color: gone ? .clear : .black, location: 0), .init(color: .black, location: 0.04), .init(color: .black, location: 0.92), .init(color: over > 0 && !gone ? .clear : .black, location: 1)], startPoint: .leading, endPoint: .trailing) }
            .task(id: over) {
                gone = false
                guard over > 1, !still else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2.6)); guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: Double(over) / 34 + 0.7)) { gone = true }
                    try? await Task.sleep(for: .seconds(Double(over) / 34 + 3)); guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: 0.6)) { gone = false }
                    try? await Task.sleep(for: .seconds(6))
                }
            }
    }
}

struct Credits: View {
    let song: Song, size: CGFloat
    @Environment(Way.self) private var way
    var body: some View {
        let names = song.artists + (song.al.map { $0.name == song.name ? "" : Say.comma + $0.name } ?? "")
        Menu { Leads(song: song) } label: { Text(names).font(.zy(size)).foregroundStyle(Color.ink2).lineLimit(1).multilineTextAlignment(.leading) }.buttonStyle(Press())
    }
}

/// To the ones who made it, and the record it is on.
struct Leads: View {
    let song: Song
    @Environment(Way.self) private var way
    var body: some View {
        ForEach(song.a.prefix(3), id: \.self) { a in Button { way.open(.artist(id: a.id, name: a.name)) } label: { Label(a.name, systemImage: "music.microphone") } }
        if let al = song.al, let id = al.id { Button { way.open(.album(id: id, name: al.name), face: song.c) } label: { Label(al.name, systemImage: "square.stack") } }
    }
}

private struct More: View {
    let song: Song
    @Environment(Way.self) private var way
    var body: some View {
        Menu {
            Leads(song: song)
            Divider()
            Button { Player.shared.asking = true } label: { Label("用什么放歌", systemImage: "hifispeaker") }
            ShareLink(item: URL(string: "https://music.youtube.com/watch?v=\(song.v)")!) { Label("分享", systemImage: "square.and.arrow.up") }
        } label: { GlyphView(.more, 24).foregroundStyle(Color.ink).frame(width: 46, height: 46).contentShape(.rect) }.buttonStyle(Press(scale: 0.86)).accessibilityLabel(Text("更多"))
    }
}

/// What a listener says to a song stands at both ends, the music between.
struct Controls: View {
    let song: Song
    private var player: Player { .shared }
    var body: some View {
        HStack(spacing: 0) {
            Button { Bump.press(); player.refuse() } label: { GlyphView(.no, 25, pen: 2).foregroundStyle(Color.ink2).frame(width: 56, height: 64) }.accessibilityLabel(Text("不想听这首"))
            Spacer(minLength: 0)
            if player.source == .music { out } else { transport }
            Spacer(minLength: 0)
            Heart(song: song, size: 27).frame(width: 56, height: 64)
        }.foregroundStyle(Color.ink).buttonStyle(Press(scale: 0.86))
    }
    /// The other app plays: there is one thing to press here, and it says so.
    private var out: some View {
        Button { Bump.press(); player.handOver() } label: {
            HStack(spacing: 9) { Text("在 YouTube Music 里放").font(.zy(16, .semibold)).lineLimit(1).minimumScaleFactor(0.8); GlyphView(.out, 18, pen: 2.4) }
                .foregroundStyle(Color.ground).opacity(player.handing ? 0.5 : 1).padding(.horizontal, 22).frame(height: 56).background(Color.paper, in: .capsule).frame(height: 72)
        }.buttonStyle(Press())
    }
    private var transport: some View {
        HStack(spacing: 0) {
            Button { Bump.press(); player.previous() } label: { GlyphView(.prev, 31).frame(width: 60, height: 64) }.accessibilityLabel(Text("上一首"))
            Spacer(minLength: 0)
            Button { Bump.press(); player.toggle() } label: {
                PlayGlyph(on: player.playing, size: 31, waits: player.waits).foregroundStyle(Color.ground).frame(width: 72, height: 72).background(Color.paper, in: .circle)
            }.accessibilityLabel(player.playing ? Text("暂停") : Text("播放"))
            Spacer(minLength: 0)
            Button { Bump.press(); player.next() } label: { GlyphView(.next, 31).frame(width: 60, height: 64) }.accessibilityLabel(Text("下一首"))
        }
    }
}

private struct Feet: View {
    private var stage: Stage { .shared }
    private var player: Player { .shared }
    var body: some View {
        HStack(spacing: 0) {
            foot(.words, .words, "歌词")
            Spacer()
            if player.source == .apple { Route().frame(width: 48, height: 48).accessibilityLabel(Text("播放到别的设备")) } else {
                // the one way out of here says where it goes; whoever has made it the rule gets the way back instead
                let away = player.source == .music
                Button { Bump.press(); if away { player.here() } else { player.handOver() } } label: {
                    HStack(spacing: 7) { Text(away ? "改在知音里放" : "去 YouTube Music 接着听").font(.zy(14, .medium)).lineLimit(1).minimumScaleFactor(0.8); if !away { GlyphView(.out, 15, pen: 2) } }
                        .foregroundStyle(Color.ink).opacity(player.handing ? 0.4 : 1).padding(.horizontal, 16).frame(height: 36).background(.white.opacity(0.13), in: .capsule).frame(height: 48)
                }.buttonStyle(Press()).accessibilityHint(away ? Text(verbatim: "") : Text("锁屏也不停，要有 Premium"))
            }
            Spacer()
            foot(.queue, .list, "接下来")
        }
    }
    private func foot(_ f: Stage.Face, _ g: Glyph, _ name: LocalizedStringKey) -> some View {
        let on = stage.face == f
        return Button { Bump.step(); stage.show(on ? .sleeve : f) } label: {
            GlyphView(g, 24).foregroundStyle(on ? Color.ground : Color.ink).frame(width: 42, height: 42)
                .background(Color.ink.opacity(on ? 1 : 0), in: .rect(cornerRadius: 10)).frame(width: 52, height: 48).animation(Move.quick, value: on)
        }.buttonStyle(Press(scale: 0.88)).accessibilityLabel(Text(name)).accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct Seek: View {
    @State private var held: Double?
    @State private var from = 0.0
    private var player: Player { .shared }
    var body: some View {
        let d = max(player.length, 1), t = held ?? player.elapsed
        VStack(spacing: 0) {
            GeometryReader { box in
                let w = box.size.width, k = min(1, max(0, t / d))
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.2))
                    Capsule().fill(.white.opacity(held == nil ? 0.86 : 1)).frame(width: max(5, w * k)).animation(held == nil ? .linear(duration: 0.25) : nil, value: k)
                }
                .frame(height: held == nil ? 5 : 11).frame(maxHeight: .infinity)
                .opacity(player.waits ? 0.5 : 1).animation(Move.quick, value: player.waits)
                .animation(Move.step, value: held == nil)
                .contentShape(.rect)
                .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { g in
                    if held == nil { from = player.elapsed; Bump.step() }
                    // the line goes with the finger from where it was; a tap far from it jumps there
                    let to = min(d, max(0, abs(g.translation.width) < 3 && abs(g.startLocation.x - w * from / d) > 44 ? d * g.location.x / w : (abs(g.startLocation.x - w * from / d) > 44 ? d * g.location.x / w : from + d * g.translation.width / w)))
                    if (to == 0 || to == d), held != to { Bump.wall() }
                    held = to
                }.onEnded { g in if let h = held { player.seek(h) }; held = nil })
            }.frame(height: 30)
            HStack { Text(clock(t)); Spacer(); Text(verbatim: d > 1 ? "-" + clock(d - t) : clock(0)) }
                .font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(.white.opacity(held == nil ? 0.66 : 1)).padding(.top, -3)
        }
        .accessibilityElement().accessibilityLabel(Text("进度")).accessibilityValue(Text(verbatim: "\(clock(t)) / \(clock(d))"))
        .accessibilityAdjustableAction { player.seek(min(d, max(0, player.elapsed + ($0 == .increment ? 10 : -10)))) }
    }
}

struct WordsView: View {
    /// How bright a line is, so many lines from the one being sung: what comes next can be read, the far ones only seen.
    private static func lit(_ far: Int) -> Double { far == 0 ? 1 : far < 0 ? max(0.2, 0.4 + Double(far) * 0.1) : max(0.24, 0.62 - Double(far) * 0.1) }
    @State private var free = Date.distantPast        // a hand on the words: they stop following for a while
    private var player: Player { .shared }
    private var stage: Stage { .shared }
    var body: some View {
        let lines = player.words?.lines ?? [], timed = player.words?.timed ?? false, at = player.line
        ScrollViewReader { to in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    // before the first line is sung, that is what is going on
                    if timed, let first = lines.first, first.t > 2, !first.x.isEmpty {
                        Text(verbatim: "♪").font(.zy(28, .semibold)).foregroundStyle(.white.opacity(at == nil ? 1 : 0.2)).padding(.vertical, 11).padding(.horizontal, 24)
                            .animation(Move.step, value: at == nil).accessibilityHidden(true)
                    }
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(l.x.isEmpty ? "♪" : l.x).font(.zy(timed ? 28 : 21, .semibold)).tracking(-0.2).lineSpacing(2)
                            if let tr = l.tr, !tr.isEmpty { Text(tr).font(.zy(16.5, .medium)).opacity(0.86) }
                        }
                        .foregroundStyle(.white.opacity(timed ? Self.lit(i - (at ?? -1)) : 0.86))
                        .scaleEffect(timed && i != at ? 0.965 : 1, anchor: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, timed ? 11 : 5).padding(.horizontal, 24)
                        .contentShape(.rect).id(i)
                        .onTapGesture { stage.quiet = false; stage.touched += 1; if timed { Bump.step(); free = .distantPast; player.seek(l.t) } }
                        .animation(Move.step, value: at)
                    }
                    if player.words != nil, lines.isEmpty { Text("这首没有找到歌词").font(.zy(16)).foregroundStyle(Color.ink3).padding(24) }
                    if player.missed { Text("没有连上，歌词连上就来").font(.zy(16)).foregroundStyle(Color.ink3).padding(24) }
                }.padding(.top, 30).padding(.bottom, 180)
            }
            .scrollIndicators(.hidden)
            .mask { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.07), .init(color: .black, location: 0.86), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
            .onScrollPhaseChange { _, p in if p == .interacting { free = .now.addingTimeInterval(4); stage.quiet = false; stage.touched += 1 } }
            .task(id: "\(stage.touched)#\(player.playing)#\(timed)#\(player.isOpen)") {      // nobody has touched anything: the words get the screen
                guard player.playing, timed, player.isOpen else { stage.quiet = false; return }
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { stage.quiet = true }
            }
            .animation(Move.stage, value: stage.quiet)
            .onChange(of: at, initial: true) { old, new in
                guard let new, Date.now > free else { return }
                if old == new { to.scrollTo(new, anchor: UnitPoint(x: 0, y: 0.28)) } else { withAnimation(.spring(response: 0.6, dampingFraction: 0.92)) { to.scrollTo(new, anchor: UnitPoint(x: 0, y: 0.28)) } }
            }
        }
    }
}

struct QueueView: View {
    private var player: Player { .shared }
    var body: some View {
        let next = player.upcoming
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("接下来").font(.zy(17, .semibold)).foregroundStyle(Color.ink)
                    Text("\(next.count) 首").font(.zy(13)).monospacedDigit().foregroundStyle(Color.ink2).contentTransition(.numericText())
                }
                Spacer()
                mode(.mix, "随机", on: false) { withAnimation(Move.step) { player.shuffle() } }.disabled(next.count < 2)
                mode(.loop, "单曲循环", on: player.loop) { player.loop.toggle() }
            }.padding(.leading, 24).padding(.trailing, 18).padding(.top, 8).padding(.bottom, 4)
            List {
                ForEach(Array(next.prefix(60).enumerated()), id: \.element.v) { i, s in
                    Button { player.jump(to: player.index + 1 + i) } label: {
                        HStack(spacing: 12) {
                            Cover(s, 46, corner: 5)
                            VStack(alignment: .leading, spacing: 2) { SongTitle(song: s, size: 16); Text(s.artists).font(.zy(13.5)).foregroundStyle(Color.ink2).lineLimit(1) }
                            Spacer(minLength: 0)
                            GlyphView(.grip, 20).foregroundStyle(.white.opacity(0.36)).accessibilityHidden(true)
                        }.contentShape(.rect)
                    }.buttonStyle(Press(scale: 0.985))
                    .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 7, leading: 24, bottom: 7, trailing: 24))
                }
                .onMove { Bump.land(); player.move($0, $1) }.onDelete { player.drop($0) }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).scrollIndicators(.hidden).environment(\.defaultMinListRowHeight, 0)
            .mask { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.03), .init(color: .black, location: 0.92), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
        }
    }
    private func mode(_ g: Glyph, _ name: LocalizedStringKey, on: Bool, _ act: @escaping () -> Void) -> some View {
        Button { Bump.step(); act() } label: {
            GlyphView(g, 22).foregroundStyle(on ? Color.ground : Color.ink).frame(width: 40, height: 36).background(Color.ink.opacity(on ? 1 : 0.12), in: .rect(cornerRadius: 9)).frame(width: 48, height: 46).animation(Move.quick, value: on)
        }.buttonStyle(Press(scale: 0.88)).accessibilityLabel(Text(name)).accessibilityAddTraits(on ? .isSelected : [])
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

/// The sleeve's own light over a whole surface. It drifts while the song plays, drawn by the system without waking the app.
struct Glow: View {
    var moving = false
    private struct Lit: Identifiable { let id = UUID(), image: UIImage }
    @State private var lights: [Lit] = []
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let c = Player.shared.current?.c ?? ""
        ZStack {
            Color.raised
            // the next light comes up over the last, which stays until it is covered: no dark between two songs
            ForEach(lights) { Drift(image: $0.image, moving: moving && !still && Player.shared.sounding).transition(.asymmetric(insertion: .opacity, removal: .identity)) }
            LinearGradient(colors: [.black.opacity(0), .black.opacity(0.28)], startPoint: .center, endPoint: .bottom)
        }
        .ignoresSafeArea().accessibilityHidden(true).allowsHitTesting(false)
        .onAppear { if let l = Covers.shared.litAlready(c) { lights = [Lit(image: l.image)] } }
        .task(id: c) {
            guard !c.isEmpty, let l = await Covers.shared.light(c), !Task.isCancelled, lights.last?.image !== l.image else { return }
            withAnimation(.easeOut(duration: 0.7)) { lights.append(Lit(image: l.image)) }
            try? await Task.sleep(for: .seconds(0.8))
            if !Task.isCancelled { lights.removeFirst(lights.count - 1) }
        }
    }
}

private struct Drift: UIViewRepresentable {
    let image: UIImage, moving: Bool
    final class Room: UIView {
        let a = CALayer(), b = CALayer()
        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true; isUserInteractionEnabled = false
            for l in [a, b] { l.contentsGravity = .resizeAspectFill; l.magnificationFilter = .linear; layer.addSublayer(l) }
            b.opacity = 0.5
            for (l, s) in [(a, 46.0), (b, -61.0)] {
                let t = CABasicAnimation(keyPath: "transform.rotation.z")
                t.byValue = s > 0 ? Double.pi * 2 : -Double.pi * 2; t.duration = abs(s); t.repeatCount = .infinity; t.isRemovedOnCompletion = false
                t.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 24)
                l.add(t, forKey: "drift")
            }
            layer.speed = 0
        }
        required init?(coder: NSCoder) { nil }
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            let d = hypot(bounds.width, bounds.height) * 1.06, m = CGPoint(x: bounds.midX, y: bounds.midY)
            a.bounds = CGRect(x: 0, y: 0, width: d, height: d); a.position = m
            b.bounds = CGRect(x: 0, y: 0, width: d * 1.2, height: d * 1.2); b.position = CGPoint(x: m.x + bounds.width * 0.25, y: m.y - bounds.height * 0.12)
            CATransaction.commit()
        }
        /// Its clock stops and goes on, so it never jumps.
        func run(_ on: Bool) {
            guard on != (layer.speed == 1) else { return }
            if on { let was = layer.timeOffset; layer.speed = 1; layer.timeOffset = 0; layer.beginTime = 0; layer.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - was }
            else { let now = layer.convertTime(CACurrentMediaTime(), from: nil); layer.speed = 0; layer.timeOffset = now }
        }
    }
    func makeUIView(context: Context) -> Room { let r = Room(); r.a.contents = image.cgImage; r.b.contents = image.cgImage; return r }
    func updateUIView(_ r: Room, context: Context) { r.run(moving) }
}
