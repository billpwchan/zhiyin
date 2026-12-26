import AuthenticationServices
import SafariServices
import SwiftUI

/// The first page: a wall of sleeves moving past, and one thing to press.
struct WelcomeView: View {
    @State private var sleeves: [String] = []
    @State private var trouble: LocalizedStringKey?
    @State private var busy = false
    @Environment(\.webAuthenticationSession) private var browser
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack(alignment: .bottom) {
            wall.ignoresSafeArea()
            LinearGradient(stops: [.init(color: .ground.opacity(0), location: 0), .init(color: .ground.opacity(0.86), location: 0.36), .init(color: .ground, location: 0.6)], startPoint: .top, endPoint: .bottom)
                .frame(height: 540).frame(maxHeight: .infinity, alignment: .bottom).ignoresSafeArea()
            LinearGradient(colors: [.ground.opacity(0.7), .ground.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 130).frame(maxHeight: .infinity, alignment: .top).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                Mark(side: 64).padding(.leading, -12)
                Text("知音").font(.zy(40, .semibold)).foregroundStyle(Color.ink).padding(.top, 14)
                Text("每天早上，从你喜欢的歌里排好一张新歌单。").font(.zy(17)).lineSpacing(4).foregroundStyle(Color.ink2).padding(.top, 8)
                Button { Task { await enter() } } label: {
                    HStack(spacing: 10) { if busy { ProgressView().tint(Color.ground) }; Text("登录").font(.zy(17, .semibold)) }
                        .frame(maxWidth: .infinity).frame(height: 54).foregroundStyle(Color.ground).background(Color.paper, in: .rect(cornerRadius: 11))
                }.buttonStyle(Press()).disabled(busy).padding(.top, 28)
                Text(trouble ?? "用你在知音网站上的账号").font(.zy(14)).foregroundStyle(trouble == nil ? Color.ink3 : Color.amber).padding(.top, 12)
            }.padding(.horizontal, 24).padding(.bottom, 24)
        }
        .task { await fill() }
    }

    private var wall: some View {
        GeometryReader { box in
            let n = 3, side = (box.size.width - 8) / CGFloat(n), rows = Int(box.size.height / side) + 3
            TimelineView(.animation(minimumInterval: 1 / 60, paused: still || sleeves.isEmpty)) { t in
                let run = Double(rows) * Double(side + 4), y = still ? 0 : (t.date.timeIntervalSinceReferenceDate * 9).truncatingRemainder(dividingBy: run)
                HStack(alignment: .top, spacing: 4) {
                    ForEach(0 ..< n, id: \.self) { c in
                        VStack(spacing: 4) { ForEach(0 ..< rows * 2, id: \.self) { r in
                            if !sleeves.isEmpty { Cover(sleeves[((r % rows) * n + c) % sleeves.count], side, corner: 0) }
                        } }.offset(y: CGFloat(-y) - (c == 1 ? side / 2 : 0))
                    }
                }
            }
        }.opacity(sleeves.isEmpty ? 0 : 0.85).animation(.easeOut(duration: 0.8), value: sleeves.isEmpty)
    }

    /// What the wall shows is the site's made-up listener: the same page anybody sees before signing in.
    private func fill() async {
        nonisolated struct Sample: Decodable, Sendable {
            nonisolated struct Edition: Decodable, Sendable { let lanes: [L] }
            nonisolated struct L: Decodable, Sendable { let picks: [P] }
            nonisolated struct P: Decodable, Sendable { let thumb: String?, type: String? }
            let edition: Edition?
        }
        guard let s: Sample = try? await Server.shared.get("api/state") else { return }
        sleeves = Array(Set((s.edition?.lanes ?? []).flatMap(\.picks).compactMap(\.thumb).filter { $0.contains("googleusercontent") })).shuffled()
    }

    private func enter() async {
        busy = true; trouble = nil
        defer { busy = false }
        let door = Server.shared.door()
        do {
            let back = try await browser.authenticate(using: door.url, callback: .customScheme("zhiyin"), additionalHeaderFields: [:])
            try await Server.shared.enter(back, door)
            await Shelf.shared.open()
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
        } catch { trouble = "没有登录成功，再试一次" }
    }
}

/// What plays the songs. Nobody is asked: it is here for whoever wants another way than the one that works at once.
struct SourceView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var tall: CGFloat = 420
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("用什么放歌").h1().padding(.bottom, 8)
            Sources { dismiss() }
        }
        .padding(.horizontal, 24).padding(.top, 34).padding(.bottom, 20)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
        .frame(maxHeight: .infinity, alignment: .top)
        .presentationDetents([.height(tall)]).presentationBackground(Color(white: 0.085)).presentationDragIndicator(.visible)
    }
}

struct Sources: View {
    var done: () -> Void = {}
    @State private var door: AppleMusic.Door?
    @State private var asking = false
    private var player: Player { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            option(.youtube, "就在知音里放。锁屏或离开会停")
            option(.apple, apple)
            option(.music, "按播放就打开它。锁屏不停，要有 Premium")
        }
        .task { door = await AppleMusic.door() }
    }
    private var apple: LocalizedStringKey {
        switch door {
        case .open: "就在知音里放，锁屏不停"
        case .noSubscription: "这个 Apple 账号还没有订阅"
        case .refused: "还没有允许知音使用 Apple Music"
        case .unknown: "没有连上 Apple Music，稍后再试"
        default: "就在知音里放，锁屏不停，要有订阅"
        }
    }
    private func option(_ s: Source, _ about: LocalizedStringKey) -> some View {
        let on = player.source == s, shut = s == .apple && (door == .noSubscription || door == .refused)
        return Button {
            Bump.step()
            if s == .apple, door == .noSubscription { UIApplication.shared.open(URL(string: "https://music.apple.com/subscribe")!); return }
            if s == .apple, door == .refused { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!); return }
            asking = s == .apple
            Task {
                let d = await player.choose(s)
                asking = false
                if let d { door = d; if d != .open { return } }
                done()
            }
        } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: s.name).font(.zy(18, .medium)).foregroundStyle(Color.ink)
                    Text(about).font(.zy(14.5)).lineSpacing(2).foregroundStyle(Color.ink2).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                ZStack {
                    if s == .apple, asking { ProgressView().tint(Color.ink) }
                    else if shut { GlyphView(.out, 18).foregroundStyle(Color.ink2) }
                    else { GlyphView(.check, 24, pen: 2.4).foregroundStyle(Color.amber).scaleEffect(on ? 1 : 0.6).opacity(on ? 1 : 0).animation(Move.step, value: on) }
                }.frame(width: 28)
            }.padding(.vertical, 15).contentShape(.rect)
        }.buttonStyle(Press(scale: 0.985)).accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct SettingsView: View {
    @State private var leaving = false
    @State private var reading = false
    @Environment(\.dismiss) private var dismiss
    private var player: Player { .shared }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack { Text("账号与播放").h1(); Spacer(); Button { dismiss() } label: { GlyphView(.no, 22, pen: 2).foregroundStyle(Color.ink2).frame(width: 34, height: 34).background(Color.fill, in: .circle).frame(width: 46, height: 46) }.padding(.trailing, -8).accessibilityLabel(Text("关闭")) }
                Text("用什么放歌").h2().padding(.top, 26).padding(.bottom, 2)
                Sources()
                Text("账号").h2().padding(.top, 30).padding(.bottom, 6)
                line("在网站上管理账号") { UIApplication.shared.open(Server.shared.origin) }
                line("语言") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
                line("隐私", away: false) { reading = true }
                    .sheet(isPresented: $reading) { Reader(url: Server.shared.origin.appending(path: "privacy")).ignoresSafeArea() }
                Button { leaving = true } label: { Text("退出登录").font(.zy(17)).foregroundStyle(Color.heart).frame(maxWidth: .infinity, alignment: .leading).frame(height: 54).contentShape(.rect) }
                    .confirmationDialog("退出后，这台手机上的曲库会删掉", isPresented: $leaving, titleVisibility: .visible) {
                        Button("退出登录", role: .destructive) { dismiss(); if player.playing { player.toggle() }; Shelf.shared.forget() }
                    }
            }.padding(.horizontal, 24).padding(.vertical, 24)
        }
        .buttonStyle(Press(scale: 0.985)).scrollIndicators(.hidden).presentationBackground(Color(white: 0.085)).presentationDragIndicator(.visible)
    }
    private func line(_ name: LocalizedStringKey, away: Bool = true, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { HStack { Text(name).font(.zy(17)).foregroundStyle(Color.ink); Spacer(); if away { GlyphView(.out, 17).foregroundStyle(Color.ink3) } }.frame(height: 54).contentShape(.rect) }.buttonStyle(Press(scale: 0.985))
    }
}

/// A page of the site to read, without leaving.
private struct Reader: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ c: SFSafariViewController, context: Context) {}
}
