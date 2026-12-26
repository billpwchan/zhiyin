import SwiftUI

struct RootView: View {
    @State private var way = Way()
    @Environment(\.scenePhase) private var phase
    private var player: Player { .shared }
    private var shelf: Shelf { .shared }

    var body: some View {
        ZStack {
            if shelf.stage == .signedOut { WelcomeView().transition(.opacity) } else { app }
            VStack { Spacer(); Said().padding(.bottom, player.isOpen || shelf.stage == .signedOut ? 40 : Bar.height + (player.needsWindow ? Mini.window : Mini.height) + 18) }
        }
        .environment(way).buttonStyle(Press())
        .animation(.easeOut(duration: 0.25), value: shelf.stage == .signedOut)
        .task { await shelf.open(); player.ready(shelf.today) }
        .onChange(of: shelf.stage) {
            if shelf.stage == .ready { player.ready(shelf.today) }
            if shelf.stage == .signedOut { way.paths = [:]; way.tab = .today; way.settings = false; Asks.shared.clear() }     // nothing of theirs for the next one
        }
        .onChange(of: shelf.date) { player.ready(shelf.today) }
        .onChange(of: phase) { if phase == .active { Task { await shelf.refresh() } } }
        .statusBarHidden(false)
    }

    private var app: some View {
        GeometryReader { box in
            ZStack(alignment: .bottom) {
                Glow(strength: 0.5)
                ZStack {
                    stack(.today) { TodayView() }
                    stack(.music) { MusicView() }
                    stack(.search) { SearchView() }
                }.accessibilityHidden(player.isOpen)
                Bar().ignoresSafeArea(player.needsWindow ? [] : .keyboard, edges: .bottom)
                    .opacity(way.typing && !player.needsWindow ? 0 : 1).allowsHitTesting(!way.typing || player.needsWindow).accessibilityHidden(player.isOpen)
                NowView()
                    .frame(width: box.size.width, height: box.size.height)
                    .offset(y: player.isOpen ? 0 : box.size.height + box.safeAreaInsets.top + box.safeAreaInsets.bottom + 40)
                    .animation(.snappy(duration: 0.34, extraBounce: 0), value: player.isOpen)
                    .accessibilityHidden(!player.isOpen).ignoresSafeArea(.keyboard)
                Window().ignoresSafeArea(.keyboard).animation(.snappy(duration: 0.34, extraBounce: 0), value: player.isOpen)
            }
        }
        .overlay { if shelf.stage == .failed { ZStack { Color.ground.ignoresSafeArea(); Failed(text: "没有连上知音") { Task { await shelf.refresh(force: true) } } } } }
        .sheet(isPresented: Bindable(way).settings) { SettingsView() }
    }

    private func stack<V: View>(_ t: Way.Tab, @ViewBuilder _ root: () -> V) -> some View {
        NavigationStack(path: Binding(get: { way.paths[t] ?? [] }, set: { way.paths[t] = $0 })) {
            root().navigationDestination(for: Place.self) { p in
                switch p {
                case .today: TodayView(whole: true)
                case .kind(let l): KindView(lane: l)
                case .artist(let id, let name): ArtistView(id: id, name: name)
                case .album(let id, let name): AlbumView(id: id, name: name)
                case .asked(let a): AskedView(made: a)
                }
            }
        }
        .opacity(way.tab == t ? 1 : 0).allowsHitTesting(way.tab == t).accessibilityHidden(way.tab != t)
    }
}

/// The tabs, and the song playing above them.
struct Bar: View {
    static let height: CGFloat = 50
    @Environment(Way.self) private var way
    var body: some View {
        VStack(spacing: 0) {
            if Player.shared.current != nil { Mini().padding(.horizontal, 8).padding(.bottom, 6) }
            HStack(spacing: 0) {
                tab(.today, .day, "今天"); tab(.music, .shelf, "我的音乐"); tab(.search, .find, "搜索")
            }.frame(height: Self.height)
        }
        .background(alignment: .bottom) {
            LinearGradient(stops: [.init(color: .ground.opacity(0), location: 0), .init(color: .ground.opacity(0.7), location: 0.3), .init(color: .ground.opacity(0.985), location: 0.62), .init(color: .ground, location: 1)], startPoint: .top, endPoint: .bottom)
                .padding(.top, -26).ignoresSafeArea()
        }
    }
    private func tab(_ t: Way.Tab, _ g: Glyph, _ name: LocalizedStringKey) -> some View {
        Button { Bump.step(); way.press(t) } label: {
            VStack(spacing: 3) { GlyphView(g, 24); Text(name).font(.system(size: 11, weight: .medium)) }
                .foregroundStyle(way.tab == t ? Color.ink : Color.ink3).frame(maxWidth: .infinity).frame(height: 50).contentShape(.rect)
        }.buttonStyle(Press()).accessibilityAddTraits(way.tab == t ? [.isButton, .isSelected] : .isButton)
    }
}

/// The song playing, one line high; YouTube's window needs its two hundred points while it plays.
struct Mini: View {
    static let height: CGFloat = 64, window: CGFloat = 216       // nothing may lie over YouTube's picture
    @State private var drag: CGFloat = 0
    private var player: Player { .shared }

    var body: some View {
        if let s = player.current {
            let video = player.needsWindow
            HStack(alignment: .center, spacing: 12) {
                Art(song: s, side: video ? 200 : 48, corner: 4, small: true)
                VStack(alignment: .leading, spacing: 2) {
                    SongTitle(song: s, size: video ? 17 : 15.5, weight: .medium, lines: video ? 3 : 1)
                    Text(s.artists).font(.zy(13.5)).foregroundStyle(Color.ink2).lineLimit(1)
                    if video { Spacer(minLength: 0); HStack(spacing: 4) { buttons }.padding(.leading, -12) }
                }.padding(.top, video ? 6 : 0)
                Spacer(minLength: 0)
                if !video { HStack(spacing: 0) { buttons } }
            }
            .padding(8).frame(height: video ? Self.window : Self.height)
            .background { RoundedRectangle(cornerRadius: 11).fill(Color.raised) }
            .overlay(alignment: .bottom) {
                GeometryReader { box in Capsule().fill(Color.white.opacity(0.5)).frame(width: box.size.width * min(1, player.elapsed / max(1, player.length)), height: 2) }
                    .frame(height: 2).padding(.horizontal, 10).opacity(player.elapsed > 0 ? 1 : 0)
            }
            .contentShape(.rect)
            .onTapGesture { player.isOpen = true }
            .gesture(Stage.shared.barHand())
            .animation(.smooth(duration: 0.3), value: video)
            .accessibilityAction(named: Text("打开播放页")) { player.isOpen = true }
        }
    }
    @ViewBuilder private var buttons: some View {
        Button { Bump.press(); player.toggle() } label: { GlyphView(player.playing ? .pause : .play, 25).frame(width: 46, height: 46).contentShape(.rect) }
            .buttonStyle(Press(scale: 0.9)).foregroundStyle(Color.ink).accessibilityLabel(player.playing ? Text("暂停") : Text("播放"))
        Button { Bump.press(); player.next() } label: { GlyphView(.next, 23).frame(width: 46, height: 46).contentShape(.rect) }
            .buttonStyle(Press(scale: 0.9)).foregroundStyle(Color.ink).accessibilityLabel(Text("下一首"))
    }
}

/// One line about what just happened, with a way back.
struct Said: View {
    @State private var shown: Player.Notice?
    var body: some View {
        Group {
            if let n = shown {
                HStack(spacing: 16) {
                    Text(n.text).font(.zy(15)).foregroundStyle(Color.ink).lineLimit(2)
                    if let undo = n.undo { Button("撤销") { undo(); shown = nil }.font(.zy(15, .semibold)).foregroundStyle(Color.amber) }
                }.padding(.horizontal, 16).padding(.vertical, 12).background(Color(white: 0.17), in: .rect(cornerRadius: 10)).padding(.horizontal, 20)
                    .transition(.opacity.combined(with: .offset(y: 10))).id(n.id)
            }
        }
        .animation(.easeOut(duration: 0.2), value: shown)
        .onChange(of: Player.shared.notice) { _, n in
            shown = n
            guard let n else { return }
            AccessibilityNotification.Announcement(n.text).post()
            Task { try? await Task.sleep(for: .seconds(n.undo == nil ? 3 : 6)); if shown == n { shown = nil } }
        }
    }
}
