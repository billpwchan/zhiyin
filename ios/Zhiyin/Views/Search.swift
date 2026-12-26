import SwiftUI

nonisolated struct Asked: Codable, Hashable, Identifiable, Sendable { let id: String, q: String, name: String, songs: [Song] }
nonisolated struct AskedList: Codable, Sendable { let asks: [Asked], running: Bool, error: String? }

/// Lists made from a sentence.
@Observable
final class Asks {
    static let shared = Asks()
    private(set) var all: [Asked] = []
    private(set) var asking: String?
    private(set) var trouble: String?

    func load() async {
        let me = Server.shared.pass
        if let r: AskedList = try? await Server.shared.get("api/asks"), Server.shared.pass == me { all = r.asks }
    }
    /// Somebody else may hold this phone next.
    func clear() { all = []; asking = nil; trouble = nil }

    func ask(_ q: String, _ way: Way) async {
        guard asking == nil else { return }
        let me = Server.shared.pass
        asking = q; trouble = nil
        defer { if Server.shared.pass == me { asking = nil } }
        do {
            let _: Nothing = try await Server.shared.post("api/ask", ["q": q])
            for _ in 0 ..< 150 {
                try await Task.sleep(for: .seconds(2))
                let r: AskedList = try await Server.shared.get("api/asks")
                guard Server.shared.pass == me else { return }
                all = r.asks
                if r.running { continue }
                if let made = all.first(where: { $0.q == q }) {
                    // still waiting for it: there it is. Gone on to something else: it says so, and waits to be opened
                    if way.tab == .search, way.paths[.search]?.isEmpty != false, !way.typing, !Player.shared.isOpen { way.open(.asked(made)) } else {
                        Player.shared.notice = Player.Notice(text: String(localized: "「\(made.name)」排好了"), label: String(localized: "打开"), stays: 10) { way.tab = .search; way.open(.asked(made)) }
                    }
                } else { trouble = r.error ?? String(localized: "没有排出来，换个说法再试") }
                return
            }
        } catch Trouble.busy(let why) { trouble = why } catch { if Server.shared.pass == me { trouble = String(localized: "没有连上，稍后再试") } }
    }
}

struct SearchView: View {
    @State private var q = ""
    @State private var found: Found?
    @State private var failed = false
    @FocusState private var typing: Bool
    @Environment(Way.self) private var way
    private var shelf: Shelf { .shared }
    private var asks: Asks { .shared }

    var body: some View {
        let words = q.trimmingCharacters(in: .whitespaces), own = shelf.own(matching: words)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if words.isEmpty { idle } else { results(words, own) }
            }.padding(.top, 74).padding(.bottom, 26)
        }
        .aboveDock()
        .scrollIndicators(.hidden).scrollDismissesKeyboard(.immediately)
        .overlay(alignment: .top) { field }
        .bare()
        .task { await asks.load() }
        .task(id: words) {
            guard !words.isEmpty else { found = nil; failed = false; return }
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            do { let r: Found = try await Server.shared.get("api/catalog/search", ["q": words]); found = r; failed = false } catch is CancellationError {} catch { found = nil; failed = true }
        }
        .onChange(of: way.again) { if way.tab == .search { typing = true } }
        .onChange(of: typing) { way.typing = typing }
    }

    private var field: some View {
        HStack(spacing: 10) {
            GlyphView(.find, 20).foregroundStyle(Color.ink3)
            TextField("", text: $q, prompt: Text("歌名、歌手，或者一句话").foregroundStyle(Color.ink3))
                .font(.zy(17)).foregroundStyle(Color.ink).focused($typing).submitLabel(.search).autocorrectionDisabled().textInputAutocapitalization(.never)
                .accessibilityLabel(Text("搜索"))
            if !q.isEmpty { Button { q = ""; typing = true } label: { GlyphView(.no, 18).foregroundStyle(Color.ink2).frame(width: 34, height: 44) }.accessibilityLabel(Text("清空")) }
        }
        .padding(.leading, 14).padding(.trailing, 8).frame(height: 50).background(Color(white: 0.15), in: .rect(cornerRadius: 10))
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 14)
        .background { LinearGradient(stops: [.init(color: .ground, location: 0.7), .init(color: .ground.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom).ignoresSafeArea(edges: .top) }
    }

    @ViewBuilder private var idle: some View {
        if let a = asks.asking { Making(q: a).padding(.top, 10) }
        if !asks.all.isEmpty {
            Text("你说过的").h2().padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 4)
            ForEach(asks.all.prefix(4)) { a in
                Button { way.open(.asked(a), grown: true) } label: {
                    HStack(spacing: 13) {
                        Mosaic(songs: a.songs, side: 50).grows(.asked(a), corner: 4)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a.name).font(.zy(16)).foregroundStyle(Color.ink).lineLimit(1)
                            if a.q != a.name { Text(a.q).font(.zy(13.5)).foregroundStyle(Color.ink2).lineLimit(1) }
                        }
                        Spacer()
                    }.padding(.vertical, 7).padding(.horizontal, 20).contentShape(.rect)
                }.buttonStyle(Press(scale: 0.985))
            }
        }
        let top = shelf.mine.filter { $0.plays > 0 }.sorted { $0.plays > $1.plays }.prefix(12)
        if !top.isEmpty {
            Text("你放得最多的").h2().padding(.horizontal, 20).padding(.top, asks.all.isEmpty ? 14 : 34).padding(.bottom, 4)
            SongList(songs: Array(top), mine: true, src: "find")
        }
    }

    @ViewBuilder private func results(_ words: String, _ own: [Song]) -> some View {
        if !own.isEmpty {
            Text("你的").h2().padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 4)
            SongList(songs: Array(own.prefix(8)), mine: true, src: "find", still: true, alone: true)
        }
        let short = words.count < 5, sentence = words.count > 3 || words.count > 1 && words.unicodeScalars.allSatisfy { $0.value > 0x2E80 }
        if sentence, own.count < 4, !short { offer(words) }
        if let f = found {
            let have = Set(own.map(\.v)), more = shelf.meet(f.songs).filter { !have.contains($0.v) }
            if !f.artists.isEmpty { Shelve(title: "歌手") { ForEach(f.artists) { FaceTile(face: $0) } } }
            if !more.isEmpty {
                Text(verbatim: "YouTube Music").h2().padding(.horizontal, 20).padding(.top, 34).padding(.bottom, 4)
                SongList(songs: Array(more.prefix(14)), src: "find", still: true, alone: true)
            }
            if own.isEmpty, more.isEmpty, f.artists.isEmpty { Text("没有找到。换个写法，或者只写歌手名试试。").font(.zy(16)).foregroundStyle(Color.ink2).padding(20) }
        } else if failed { Text("现在连不上，只能找到你自己的歌。").font(.zy(15)).foregroundStyle(Color.ink3).padding(20) }
        // a word or two is mostly a name: what bears it comes first
        if sentence, own.count < 4, short, found != nil || failed { offer(words).padding(.top, 20) }
    }

    @ViewBuilder private func offer(_ words: String) -> some View {
        if asks.asking == words { Making(q: words).padding(.top, 14) } else {
            Button { typing = false; Task { await asks.ask(words, way) } } label: {
                HStack(spacing: 12) {
                    GlyphView(.talk, 22).foregroundStyle(Color.amber).frame(width: 48, height: 48).background(Color.fill, in: .rect(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("按这句话排一张歌单").font(.zy(16)).foregroundStyle(Color.ink)
                        (asks.trouble.map { Text(verbatim: $0) } ?? Text("「\(words)」")).font(.zy(13.5)).foregroundStyle(Color.ink2).lineLimit(2)
                    }
                    Spacer()
                }.padding(.horizontal, 20).padding(.vertical, 7).contentShape(.rect)
            }.buttonStyle(Press(scale: 0.985)).padding(.top, 14)
        }
    }
}

struct Mosaic: View {
    let songs: [Song]
    var side: CGFloat = 48, corner: CGFloat = 4
    var body: some View {
        let four = Array(songs.prefix(4)), half = side / 2
        VStack(spacing: 0) {
            ForEach(0 ..< 2, id: \.self) { r in HStack(spacing: 0) { ForEach(0 ..< 2, id: \.self) { c in
                let i = r * 2 + c
                if four.indices.contains(i) { Cover(four[i], half, corner: 0) } else { Color.fill.frame(width: half, height: half) }
            } } }
        }.clipShape(.rect(cornerRadius: corner))
    }
}

struct Making: View {
    let q: String
    var body: some View {
        HStack(spacing: 12) {
            Beat(on: true).frame(width: 48, height: 48).background(Color.fill, in: .rect(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 2) {
                Text("正在排「\(q)」").font(.zy(16)).foregroundStyle(Color.ink).lineLimit(1)
                Text("大约一分钟，可以先去听别的").font(.zy(13.5)).foregroundStyle(Color.ink2)
            }
        }.padding(.horizontal, 20)
    }
}

struct AskedView: View {
    let made: Asked
    @Environment(\.plan) private var plan
    var body: some View {
        let songs = Shelf.shared.meet(made.songs), side = min(plan.size.width - 150, plan.size.height * 0.3)
        Page(name: made.name, home: "asked:" + made.id, pushed: true, cover: songs.first?.c ?? "", tall: plan.safe.top + side + 110, songs: songs, src: "ask") {
            VStack(alignment: .leading, spacing: 0) {
                Mosaic(songs: songs, side: side, corner: 8).shadow(color: .black.opacity(0.45), radius: 26, y: 14).frame(maxWidth: .infinity).padding(.top, plan.safe.top + 26).padding(.bottom, 26)
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(made.name).font(.zy(29, .bold)).tracking(-0.5).foregroundStyle(Color.ink).lineLimit(2).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                        if made.q != made.name { Text(made.q).font(.zy(15)).foregroundStyle(Color.ink2).lineLimit(2) }
                    }
                    Spacer(minLength: 0)
                    PlayDisc(songs: songs, src: "ask", side: 60)
                }
            }.padding(.horizontal, 20)
        } content: { SongList(songs: songs, src: "ask").padding(.top, 14) }
    }
}
