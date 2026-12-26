import SwiftUI

/// The tabs, the song playing, and the whole-screen player: one surface that grows from the first into the last.
struct Dock: View {
    let plan: Plan
    private var stage: Stage { .shared }
    private var player: Player { .shared }
    @State private var said: Player.Notice?
    @State private var at = (list: 0, index: 0)
    @Environment(Way.self) private var way

    var body: some View {
        let out = player.needsWindow
        Drawn(plan: plan, p: stage.p, f: stage.face == .sleeve ? 0 : 1, q: out ? 1 : 0, n: said == nil ? 0 : 1, away: way.typing ? 1 : 0, notice: said)
            .animation(Move.stage, value: out)
            .animation(Move.step, value: said?.id)
            .animation(Move.quick, value: way.typing)
            .onChange(of: player.isOpen) { stage.go(player.isOpen) }
            .onChange(of: player.current?.v) {
                let was = at
                at = (player.list, player.index)
                if was.list == at.list { stage.arrive(at.index - was.index) }
            }
            .onChange(of: player.notice) { _, n in
                said = n
                guard let n else { return }
                AccessibilityNotification.Announcement(n.text).post()
                Task { try? await Task.sleep(for: .seconds(n.stays)); if said == n { said = nil } }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                guard let r = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                withAnimation(Move.step) { stage.keys = max(0, plan.size.height - r.minY) }
            }
    }
}

/// One frame of it.
private struct Drawn: View, Animatable {
    let plan: Plan
    var p: CGFloat, f: CGFloat, q: CGFloat, n: CGFloat, away: CGFloat
    let notice: Player.Notice?
    private var stage: Stage { .shared }
    private var player: Player { .shared }

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>> {
        get { .init(.init(p, f), .init(q, .init(n, away))) }
        set { p = newValue.first.first; f = newValue.first.second; q = newValue.second.first; n = newValue.second.second.first; away = newValue.second.second.second }
    }

    var body: some View {
        // the song's line has no way in between: the first song arrives before the first frame, too early for anything to move
        let p = min(1, max(0, p)), dock = plan.dock(song: player.current == nil ? 0 : 1, said: n * (1 - p), window: q), box = mix(dock, plan.whole, p)
        let _ = note(p, dock)
        let side = mix(30, plan.screen, p)
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .top) {
                if p < 0.16 { DockGround(round: side) }        // under the player until that has come up whole: never two half things
                // made when the dock begins to rise and gone when it is down again: hidden below the screen, its buttons could still be found
                if p > 0 || player.isOpen {
                    NowView(plan: plan).frame(width: plan.size.width, height: plan.size.height).opacity(ramp(p, 0, 0.16)).allowsHitTesting(player.isOpen)
                }
                // there all the way up while a finger holds it, seen or not; gone once the player has opened: clear buttons are still buttons
                if p < 1 || !player.isOpen { DockFace(plan: plan, notice: notice, said: n, room: q, bare: p == 0 && q == 0).frame(width: dock.width, height: dock.height).opacity(1 - ramp(p, 0, 0.13)).allowsHitTesting(!player.isOpen).accessibilityHidden(p > 0.1) }
            }
            .frame(width: box.width, height: box.height, alignment: .top)
            .clipShape(.rect(cornerRadius: p == 1 ? 0 : side, style: .continuous))
            .offset(x: box.minX, y: box.minY + away * (dock.height + 60) * (1 - p))
            if player.current != nil { sleeve(p, dock) }
        }
        .frame(width: plan.size.width, height: plan.size.height, alignment: .topLeading)
        .onChange(of: p) { a, b in if b == 0, a > 0 { stage.quiet = false } }
    }

    private func note(_ p: CGFloat, _ dock: CGRect) { stage.live = p; stage.travel = dock.minY; stage.width = plan.size.width }

    /// The one sleeve. In the dock it is a small picture of its own, drawn sharp; the moment anything moves, this takes over.
    /// It has its place in the sheet by the time that is half-way up, and rides the rest with it. All of it stays on the screen.
    @ViewBuilder private func sleeve(_ p: CGFloat, _ dock: CGRect) -> some View {
        let base = max(200, stage.room.width > 0 ? stage.room.width : plan.size.width - 48)
        let held = mix(44, Plan.window, q), slot = CGRect(x: dock.minX + 10, y: dock.minY + Plan.said * n * (1 - p) + mix(8, 10, q), width: held, height: held)
        let low = mix(slot, plan.float(keys: stage.keys), q * away), open = mix(stage.room, stage.spot, stage.spot.width > 0 ? f : 0)
        let top = dock.minY * (1 - p), seen = plan.size.height - top, k = 1 - pow(1 - ramp(p, 0, 0.55), 2)
        let r = mix(low.offsetBy(dx: 0, dy: -dock.minY), open, k), side = min(r.width, max(low.width, seen - 24))
        let y = p == 0 ? r.minY : min(r.minY, max(low.minY - dock.minY, seen - 8 - side))
        SleeveView(plan: plan, base: base, scale: side / base, corner: mix(mix(11, 16, q), mix(8, 6, f), k), lift: max(q * away, p), open: p, flat: f < 0.02)
            .position(x: r.midX, y: top + y + side / 2)
            .animation(nil) { $0.opacity(p == 0 && q == 0 ? 0 : 1) }.allowsHitTesting(player.isOpen || q == 1)
    }
}

/// A song's place in a list. Another list is other places: nothing of the last one turns into something of this one.
private struct Seat: Hashable, Identifiable { let list: Int, at: Int; var id: Self { self } }

/// The sleeve, YouTube's window in it, and the ones before and after when a finger pushes. Always drawn at one size and
/// scaled: YouTube's page never has to lay itself out again.
struct SleeveView: View {
    let plan: Plan, base: CGFloat, scale: CGFloat, corner: CGFloat, lift: CGFloat, open: CGFloat, flat: Bool
    @State private var over = false          // YouTube's page alone, the sleeve behind it out
    @State private var through = true        // the brighter of the two
    private var player: Player { .shared }
    private var stage: Stage { .shared }

    var body: some View {
        let i = player.index, rest = open == 1 && !player.playing && flat && stage.swipe == 0, beside = flat && (open == 1 || stage.swipe != 0)
        ZStack {
            // a sleeve is the same view before, during and after its song: when the songs move along, nothing is swapped
            ForEach([i - 1, i, i + 1].filter { player.queue.indices.contains($0) }.map { Seat(list: player.list, at: $0) }) { seat in
                let k = seat.at
                Cover(player.queue[k], base, corner: 0).clipShape(.rect(cornerRadius: corner / scale, style: .continuous))
                    .shadow(color: .black.opacity(0.42 * lift), radius: 26 / max(0.4, scale), y: 14)
                    .scaleEffect(rest && k == i ? 0.86 : 1).animation(Move.stage, value: rest)
                    .offset(x: CGFloat(k - i) * plan.size.width).opacity(k == i || beside ? 1 : 0).animation(nil, value: i).transition(.identity)
            }
            if player.source == .youtube, player.seated {
                // YouTube's page comes out of black by itself, sooner or later. Until then the brighter of the two shows, so its black is
                // never seen; then the sleeve behind it goes out
                Color.black.clipShape(.rect(cornerRadius: corner / scale, style: .continuous)).padding(0.5)
                    .opacity(player.video && over ? 1 : 0).animation(nil, value: player.video)
                // it never leaves the tree, or the song would stop. It goes at once: what YouTube draws over a song that has stopped is not for here
                Hosted(view: player.youtube.view).clipShape(.rect(cornerRadius: corner / scale, style: .continuous))
                    .blendMode(through ? .lighten : .normal)
                    .opacity(player.video ? 1 : 0).animation(player.video ? Move.quick : nil, value: player.video)
                    .allowsHitTesting(player.video)      // an advert's own buttons have to work
            }
        }
        .frame(width: base, height: base)
        .task(id: player.video) {
            over = false; through = true
            guard player.video else { return }
            try? await Task.sleep(for: .milliseconds(1300)); guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.4)) { over = true }
            try? await Task.sleep(for: .milliseconds(500)); if !Task.isCancelled { through = false }
        }
        .offset(x: flat ? stage.swipe : 0)
        .contentShape(.rect)
        .held(!player.isOpen ? .dock : flat ? .sleeve : .page, beside: true)
        // a tap on YouTube's window is YouTube's, here as in the open player: its terms let nobody make anything else of it
        .simultaneousGesture(TapGesture().onEnded { stage.wake() })
        .scaleEffect(scale).frame(width: base * scale, height: base * scale)
        .accessibilityHidden(!player.video)
    }
}

/// What the dock is made of: glass, with the light of the sleeve in it.
struct DockGround: View {
    let round: CGFloat
    // it comes and goes with the player: the colour it had is there from the first frame
    @State private var tint: Color?
    var body: some View {
        let c = Player.shared.current?.c ?? ""
        Color.clear.glassEffect(.regular.tint((tint ?? Covers.shared.litAlready(c)?.tint ?? .raised).opacity(0.62)), in: .rect(cornerRadius: round, style: .continuous))
            .task(id: c) { if !c.isEmpty, let l = await Covers.shared.light(c), !Task.isCancelled { withAnimation(.easeOut(duration: 0.6)) { tint = l.tint } } }
            .accessibilityHidden(true)
    }
}

struct DockFace: View {
    let plan: Plan, notice: Player.Notice?, said: CGFloat, room: CGFloat, bare: Bool     // room: how far the line has grown into the card
    @Environment(Way.self) private var way
    private var player: Player { .shared }
    private var stage: Stage { .shared }

    var body: some View {
        VStack(spacing: 0) {
            if let n = notice {
                HStack(spacing: 14) {
                    Text(n.text).font(.zy(14)).lineSpacing(-1).foregroundStyle(Color.ink).lineLimit(2).truncationMode(.middle).minimumScaleFactor(0.9)
                    Spacer(minLength: 0)
                    if let undo = n.undo { Button { Bump.press(); player.notice = nil; undo() } label: { Text(n.label).font(.zy(14, .semibold)).foregroundStyle(Color.amber).lineLimit(1).fixedSize().frame(height: 44) } }
                }.padding(.horizontal, 18).frame(height: Plan.said).id(n.id).transition(.turn)
            }
            if let s = player.current { song(s) }
            HStack(spacing: 0) { tab(.today, .day, "今天"); tab(.music, .shelf, "我的音乐"); tab(.search, .find, "搜索") }.frame(height: Plan.tabs)
        }.frame(maxHeight: .infinity, alignment: .bottom)
    }

    /// One line while nothing sounds. While YouTube's window is up the line grows into a card round it: the window, and beside it
    /// what is on and what is being sung. The buttons stay under the finger that pressed them.
    private func song(_ s: Song) -> some View {
        let beside = 10 + Plan.window + 14
        return ZStack(alignment: .bottomTrailing) {
            HStack(spacing: 0) {
                along { k, i in
                    HStack(spacing: 11) {
                        let seat = Seat(list: player.list, at: k)
                        Cover(player.queue[k], 44, corner: 11).id(seat).transition(.identity).animation(nil) { $0.opacity(k == i && !bare ? 0 : 1) }.opacity(k == i ? 1 : 1 - room)
                        ZStack(alignment: .leading) { name(player.queue[k], 1).id(seat).transition(.turn) }.opacity(1 - ramp(room, 0, 0.2))
                    }
                }
                .mask { LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.92), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing) }
                Color.clear.frame(width: 90)
            }.padding(.leading, 10).padding(.trailing, 6).frame(height: Plan.row).frame(maxHeight: .infinity, alignment: .top)
            if room > 0 {
                VStack(alignment: .leading, spacing: 0) {
                    along(.topLeading) { k, i in
                        ZStack(alignment: .topLeading) {
                            VStack(alignment: .leading, spacing: 9) { name(player.queue[k], 2).padding(.trailing, 20); if k == i { Sung() } }.id(Seat(list: player.list, at: k)).transition(.turn)
                        }
                    }.clipped()
                    Heart(song: s).padding(.leading, -12).frame(height: Plan.row - 8).padding(.bottom, 4)
                }
                .overlay(alignment: .topTrailing) { GlyphView(.up, 17, pen: 2.2).foregroundStyle(Color.ink3).padding(.top, 2).accessibilityHidden(true) }     // all of this side opens the player
                .padding(.leading, beside).padding(.trailing, 12).padding(.top, 14).opacity(ramp(room, 0.55, 1)).allowsHitTesting(room == 1)
            }
            HStack(spacing: 0) {
                // the other app plays: what is pressed here opens it, and looks like it
                if player.source == .music {
                    Button { Bump.press(); player.handOver() } label: { GlyphView(.out, 23, pen: 2.2).opacity(player.handing ? 0.4 : 1).frame(width: 52, height: 52) }.accessibilityLabel(Text("在 YouTube Music 里放"))
                } else {
                    Button { Bump.press(); player.toggle() } label: { PlayGlyph(on: player.playing, size: 24, waits: player.waits).frame(width: 46, height: 52) }
                        .accessibilityLabel(player.playing ? Text("暂停") : Text("播放"))
                    Button { Bump.press(); player.next() } label: { GlyphView(.next, 22).frame(width: 44, height: 52) }.accessibilityLabel(Text("下一首"))
                }
            }.frame(height: Plan.row).padding(.trailing, 6)
        }
        .buttonStyle(Press(scale: 0.86)).foregroundStyle(Color.ink)
        .frame(height: mix(Plan.row, Plan.card, room))
        .overlay(alignment: .bottom) { Thread().padding(.horizontal, 18) }
        .contentShape(.rect)
        .onTapGesture { player.isOpen = true }
        .held(room > 0 ? .card : .dock)
        .accessibilityAction(named: Text("打开播放页")) { player.isOpen = true }
    }
    private func name(_ t: Song, _ lines: Int) -> some View {
        VStack(alignment: .leading, spacing: lines == 1 ? 1 : 3) {
            SongTitle(song: t, size: lines == 1 ? 15.5 : 16.5, weight: lines == 1 ? .medium : .semibold, lines: lines)
            Text(t.artists).font(.zy(lines == 1 ? 13 : 13.5)).foregroundStyle(Color.ink2).lineLimit(1)
        }
    }
    /// The song, and the ones before and after it when a finger pushes.
    private func along<V: View>(_ at: Alignment = .leading, @ViewBuilder _ one: @escaping (Int, Int) -> V) -> some View {
        GeometryReader { box in
            let i = player.index
            ZStack(alignment: at) {
                ForEach([i - 1, i, i + 1].filter { player.queue.indices.contains($0) }, id: \.self) { k in
                    one(k, i).frame(width: box.size.width, alignment: at)
                        .offset(x: CGFloat(k - i) * stage.width + stage.slide).opacity(k == i || stage.slide != 0 ? 1 : 0)
                }
            }.frame(maxHeight: .infinity, alignment: at)
        }
    }

    private func tab(_ t: Way.Tab, _ g: Glyph, _ name: LocalizedStringKey) -> some View {
        let on = way.tab == t
        return Button { Bump.step(); way.press(t) } label: {
            VStack(spacing: 3) {
                GlyphView(g, 23, pen: on ? 2.1 : 1.75).scaleEffect(on ? 1.04 : 1)
                Text(name).font(.system(size: 10.5, weight: on ? .semibold : .medium))
            }
            .foregroundStyle(on ? Color.ink : Color.ink2).frame(maxWidth: .infinity).frame(height: Plan.tabs).contentShape(.rect)
            .animation(Move.quick, value: on)
        }.buttonStyle(Press(scale: 0.92)).accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

/// The line being sung, small, beside the window.
private struct Sung: View {
    var body: some View {
        let player = Player.shared, line = player.line.flatMap { player.words?.lines?[$0].x } ?? ""
        ZStack(alignment: .topLeading) { Text(line).font(.zy(13.5)).lineSpacing(2).foregroundStyle(Color.ink2).lineLimit(3).id(line).transition(.turn) }
            .animation(Move.quick, value: line).accessibilityHidden(true)
    }
}

/// How far the song is, along the edge of the dock's upper line.
private struct Thread: View {
    var body: some View {
        let player = Player.shared, k = player.length > 0 ? min(1, player.elapsed / player.length) : 0
        GeometryReader { box in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.1))
                Capsule().fill(.white.opacity(0.62)).frame(width: box.size.width * k).animation(.linear(duration: 0.25), value: k)
            }
        }.frame(height: 2).accessibilityHidden(true)
    }
}

/// Play turns into pause where it stands.
struct PlayGlyph: View {
    let on: Bool, size: CGFloat
    var waits = false                        // pressed, and the song is still on its way
    var body: some View {
        ZStack {
            GlyphView(.play, size).scaleEffect(on ? 0.6 : 1).opacity(on ? 0 : 1)
            GlyphView(.pause, size).scaleEffect(on ? waits ? 0.72 : 1 : 0.6).opacity(on ? 1 : 0)
            if on, waits { Turning().frame(width: size * 1.34, height: size * 1.34).transition(.opacity) }
        }.animation(Move.quick, value: on).animation(Move.step, value: waits)
    }
}

struct Turning: View {
    var pen: CGFloat = 2.2
    @State private var round = false
    var body: some View {
        Circle().trim(from: 0, to: 0.26).stroke(style: StrokeStyle(lineWidth: pen, lineCap: .round)).rotationEffect(.degrees(round ? 270 : -90))
            .onAppear { withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { round = true } }
    }
}
