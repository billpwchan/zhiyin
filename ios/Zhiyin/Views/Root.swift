import SwiftUI

struct RootView: View {
    @State private var way = Way()
    @Environment(\.scenePhase) private var phase
    private var player: Player { .shared }
    private var shelf: Shelf { .shared }

    var body: some View {
        ZStack {
            Color.ground.ignoresSafeArea()
            if shelf.stage == .signedOut { WelcomeView().transition(.opacity) } else { app.transition(.opacity) }
        }
        .environment(way).buttonStyle(Press())
        .animation(.easeOut(duration: 0.25), value: shelf.stage == .signedOut)
        .onAppear { if !shelf.today.isEmpty { player.ready(shelf.today, day: shelf.date) } }
        .task { await shelf.open(); player.ready(shelf.today, day: shelf.date); try? await Task.sleep(for: .seconds(0.6)); player.warm() }
        .onChange(of: shelf.stage) {
            if shelf.stage == .ready { player.ready(shelf.today, day: shelf.date) }
            if shelf.stage == .signedOut { way.paths = [:]; way.face = [:]; way.tab = .today; way.settings = false; Asks.shared.clear() }     // nothing of theirs for the next one
        }
        .onChange(of: shelf.date) { player.ready(shelf.today, day: shelf.date) }
        .onChange(of: phase) { if phase == .active { Task { await shelf.refresh() } } }
    }

    private var app: some View {
        GeometryReader { box in
            let safe = box.safeAreaInsets, plan = Plan(size: CGSize(width: box.size.width, height: box.size.height + safe.top + safe.bottom), safe: safe)
            ZStack(alignment: .topLeading) {
                ZStack {
                    stack(.today) { TodayView() }
                    stack(.music) { MusicView() }
                    stack(.search) { SearchView() }
                }
                .environment(\.plan, plan)
                .overlay { if shelf.stage == .failed { ZStack { Color.ground.ignoresSafeArea(); Failed(text: "没有连上知音") { await shelf.refresh(force: true) } } } }
                .modifier(Behind(p: Stage.shared.p))
                Dock(plan: plan).ignoresSafeArea()
            }
        }
        .sheet(isPresented: Bindable(way).settings) { SettingsView().presentationCornerRadius(30) }
        .sheet(isPresented: Bindable(player).asking) { SourceView().environment(way).presentationCornerRadius(30) }
    }

    private func stack<V: View>(_ t: Way.Tab, @ViewBuilder _ root: () -> V) -> some View {
        Pages(tab: t, root: root())
            .opacity(way.tab == t ? 1 : 0).allowsHitTesting(way.tab == t)
    }
}

/// One tab's pages. A sleeve that is tapped grows into the page it leads to, and goes back into its place.
private struct Pages<Root: View>: View {
    let tab: Way.Tab, root: Root
    @Environment(Way.self) private var way
    @Namespace private var space

    var body: some View {
        NavigationStack(path: Binding(get: { way.paths[tab] ?? [] }, set: { way.paths[tab] = $0 })) {
            root.modifier(Unseen(tab: tab)).navigationDestination(for: Place.self) { p in
                Group {
                    switch p {
                    case .kind(let l): KindView(lane: l)
                    case .artist(let id, let name): ArtistView(id: id, name: name)
                    case .album(let id, let name): AlbumView(id: id, name: name)
                    case .asked(let a): AskedView(made: a)
                    }
                }
                .modifier(Unseen(tab: tab)).modifier(Grown(from: way.from[p], in: space))
            }
        }
        .environment(\.pictures, space)
    }
}
/// A page that is covered by the player or stands in another tab isn't read out. Said inside the stack: it doesn't hear it from outside.
private struct Unseen: ViewModifier {
    let tab: Way.Tab
    @Environment(Way.self) private var way
    func body(content: Content) -> some View { content.accessibilityHidden(Player.shared.isOpen || way.tab != tab) }
}
private struct Grown: ViewModifier {
    let from: String?, space: Namespace.ID
    init(from: String?, in space: Namespace.ID) { self.from = from; self.space = space }
    func body(content: Content) -> some View {
        if let from { content.navigationTransition(.zoom(sourceID: from, in: space)) } else { content }
    }
}

/// The page goes dark while the player comes over it. It is never scaled: that moves its safe area, and the page would jump when it ends.
private struct Behind: ViewModifier, Animatable {
    var p: CGFloat
    var animatableData: CGFloat { get { p } set { p = newValue } }
    func body(content: Content) -> some View {
        content
            .overlay { Color.black.opacity(0.6 * p).ignoresSafeArea().allowsHitTesting(false) }
    }
}

extension EnvironmentValues {
    @Entry var plan = Plan(size: CGSize(width: 402, height: 874), safe: EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0))
    @Entry var pictures: Namespace.ID?
    @Entry var home = ""                     // the page's name for the player: whose list is on
}
