import SwiftUI

/// Where a tap can lead, from anywhere.
enum Place: Hashable {
    case today, kind(Lane), artist(id: String?, name: String), album(id: String, name: String), asked(Asked)
}

@Observable
final class Way {
    enum Tab: Int, CaseIterable { case today, music, search }
    var tab = Tab.today
    var paths: [Tab: [Place]] = [:]
    var again = 0                            // the tab they are on, pressed once more
    var settings = false
    var typing = false                       // the keyboard is up: the bar makes room, unless YouTube's picture is in it

    func open(_ p: Place) {
        guard !Pinch.busy else { return }
        Player.shared.isOpen = false
        guard paths[tab]?.last != p else { return }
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
    var size: CGFloat = 19
    @State private var beat = 0
    var body: some View {
        let on = Shelf.shared.isLiked(song)
        Button {
            guard !Pinch.busy else { return }
            Bump.press()
            if !on { beat += 1 }
            Shelf.shared.like(song, !on)
        } label: {
            GlyphView(on ? .heartFull : .heart, size)
                .foregroundStyle(on ? Color.heart : Color.ink3)
                .keyframeAnimator(initialValue: 1.0, trigger: beat) { v, k in v.scaleEffect(k) } keyframes: { _ in
                    SpringKeyframe(1.25, duration: 0.12); SpringKeyframe(1, duration: 0.2)
                }
                .frame(width: 44, height: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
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

struct SongMenu: ViewModifier {
    let song: Song
    @Environment(Way.self) private var way
    func body(content: Content) -> some View {
        content.contextMenu {
            Button { Player.shared.putNext(song) } label: { Label("下一首放", systemImage: "text.line.first.and.arrowtriangle.forward") }
            let on = Shelf.shared.isLiked(song)
            Button { Shelf.shared.like(song, !on) } label: { Label(on ? "不再喜欢" : "喜欢", systemImage: on ? "heart.slash" : "heart") }
            ForEach(song.a.prefix(2), id: \.self) { a in
                Button { way.open(.artist(id: a.id, name: a.name)) } label: { Label(a.name, systemImage: "music.microphone") }
            }
            if let al = song.al, let id = al.id { Button { way.open(.album(id: id, name: al.name)) } label: { Label(al.name, systemImage: "square.stack") } }
            ShareLink(item: URL(string: "https://music.youtube.com/watch?v=\(song.v)")!) { Label("分享", systemImage: "square.and.arrow.up") }
            Divider()
            Button(role: .destructive) { Player.shared.dismiss(song) } label: { Label("不想听", systemImage: "xmark") }
        }
    }
}

struct SongRow: View {
    let song: Song
    var tag: String?
    var number: Int?
    let play: () -> Void
    private var player: Player { .shared }

    var body: some View {
        let here = player.marked == song
        HStack(spacing: 12) {
            Button(action: play) {
                HStack(spacing: 12) {
                    if let number, !here {
                        Text("\(number)").font(.zy(15)).monospacedDigit().foregroundStyle(Color.ink3).frame(width: 30)
                    } else if number != nil {
                        Beat(on: player.playing).frame(width: 30)
                    } else {
                        Cover(song, 48).overlay { if here { ZStack { Color.black.opacity(0.5); Beat(on: player.playing) }.clipShape(.rect(cornerRadius: 4)) } }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        SongTitle(song: song, weight: here ? .semibold : .regular)
                        Text(song.artists).font(.zy(13.5)).foregroundStyle(Color.ink2).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let tag { Text(LocalizedStringKey(tag)).font(.zy(12.5)).foregroundStyle(Color.amber) }
                }.padding(.vertical, 7).contentShape(.rect)
            }.buttonStyle(Press(scale: 0.985))
            Heart(song: song).padding(.trailing, -8)
        }
        .modifier(SongMenu(song: song))
        .accessibilityElement(children: .combine)
    }
}

struct SongList: View {
    let songs: [Song]
    var kinds: [String: String] = [:]
    var numbered = false
    var all: [Song]?                         // the list a tap plays through, when only part of it shows
    var src = "pick"

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(songs.enumerated()), id: \.element.v) { i, s in
                SongRow(song: s, tag: kinds[s.v] == "new" ? "新" : kinds[s.v] == "again" ? "再听" : nil, number: numbered ? i + 1 : nil) {
                    Player.shared.play(all ?? songs, at: (all ?? songs).firstIndex(of: s) ?? i, src: src)
                }
            }
        }.padding(.horizontal, 20)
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
                    .overlay { if here { ZStack { Color.black.opacity(0.5); if side > 40 { Beat(on: Player.shared.playing) } }.clipShape(.rect(cornerRadius: 4)) } }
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
        Button { way.open(.artist(id: face.id, name: face.name)) } label: {
            VStack(spacing: 8) {
                Cover(face.thumb, 104, corner: 52)
                Text(face.name).font(.zy(13.5)).foregroundStyle(Color.ink).lineLimit(1)
            }.frame(width: 104)
        }.buttonStyle(Press())
    }
}

/// A page of the app: scrolls under the clock, ends above the player.
struct Page<Content: View>: View {
    var pushed = false
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss
    @Environment(Way.self) private var way
    @State private var top = ScrollPosition(edge: .top)
    @State private var under = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, pushed ? 50 : 14).padding(.bottom, 26)
        }
        .aboveBar()
        .scrollIndicators(.hidden)
        .scrollPosition($top)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 8 } action: { under = $1 }
        .overlay(alignment: .top) { Fade(on: under) }
        .overlay(alignment: .topLeading) {
            if pushed {
                Button { dismiss() } label: {
                    GlyphView(.back, 24).foregroundStyle(Color.ink).frame(width: 40, height: 40)
                        .background(Color.ground.opacity(under ? 0.72 : 0), in: .circle).animation(.easeOut(duration: 0.18), value: under)
                        .frame(width: 48, height: 48).contentShape(.rect)
                }
                    .buttonStyle(Press()).padding(.leading, 6).accessibilityLabel(Text("返回"))
            }
        }
        .onChange(of: way.again) { if !pushed { withAnimation(.easeOut(duration: 0.3)) { top.scrollTo(edge: .top) } } }
        .bare()
    }
}

extension View {
    /// A page draws its own top, and the swipe back stays.
    func bare() -> some View {
        toolbar(.hidden, for: .navigationBar).containerBackground(.clear, for: .navigation).background { SwipeBack().accessibilityHidden(true) }
    }
    /// Room under the last line for the tabs and the song playing above them.
    func aboveBar() -> some View { modifier(AboveBar()) }
}

private struct AboveBar: ViewModifier {
    func body(content: Content) -> some View { content.safeAreaPadding(.bottom, Bar.height + (Player.shared.current == nil ? 0 : Mini.height + 6)) }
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
            guard g === nav?.interactiveContentPopGestureRecognizer, let v = o.view as? UIScrollView else { return false }
            return v.contentSize.width > v.bounds.width + 1
        }
    }
    func makeUIViewController(context: Context) -> Host { Host() }
    func updateUIViewController(_ c: Host, context: Context) {}
}

/// What scrolls away goes dark under the clock instead of meeting a bar.
struct Fade: View {
    let on: Bool
    var extra: CGFloat = 0
    var body: some View {
        LinearGradient(stops: [.init(color: .ground.opacity(0.94), location: 0), .init(color: .ground.opacity(0.8), location: 0.62), .init(color: .ground.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
            .frame(height: 64 + extra).ignoresSafeArea(edges: .top).opacity(on ? 1 : 0)
            .animation(.easeOut(duration: 0.18), value: on).allowsHitTesting(false)
    }
}

struct Failed: View {
    var text: LocalizedStringKey = "这一页没有读出来"
    let retry: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(text).font(.zy(16)).foregroundStyle(Color.ink2)
            Button("再试一次", action: retry).font(.zy(16, .semibold)).foregroundStyle(Color.ink)
        }.padding(20)
    }
}
