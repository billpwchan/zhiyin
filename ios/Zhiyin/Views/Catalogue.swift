import SwiftUI

struct ArtistView: View {
    let id: String?, name: String
    @State private var page: ArtistPage?
    @State private var failed = false
    @State private var more: [Song] = []
    private var shelf: Shelf { .shared }

    var body: some View {
        let own = shelf.own(by: page?.id ?? id ?? "", page?.name ?? name)
        Page(pushed: true) {
            VStack(alignment: .leading, spacing: 0) {
                Cover(page?.thumb ?? "", 168, corner: 84).padding(.bottom, 18)
                Text(page?.name ?? name).h1()
                if !own.isEmpty { Text("你喜欢 \(own.count) 首").font(.zy(15)).foregroundStyle(Color.ink2).padding(.top, 6) }
                MainButton(title: "播放", glyph: .play) { Player.shared.play(own + more, src: "station") }.padding(.top, 18).opacity(own.isEmpty && more.isEmpty ? 0.4 : 1).disabled(own.isEmpty && more.isEmpty)
            }.padding(.horizontal, 20)
            if !own.isEmpty {
                Text("你喜欢的").h2().padding(.horizontal, 20).padding(.top, 36).padding(.bottom, 4)
                SongList(songs: own)
            }
            if !more.isEmpty {
                Text(own.isEmpty ? "大家听得最多的" : "你还没喜欢过的").h2().padding(.horizontal, 20).padding(.top, 34).padding(.bottom, 4)
                SongList(songs: Array(more.prefix(10)), all: more)
            }
            if let p = page {
                releases("专辑", p.releases.filter { $0.kind == "albums" })
                releases("单曲", p.releases.filter { $0.kind != "albums" })
                if !p.related.isEmpty { Shelve(title: "相近的歌手") { ForEach(p.related) { FaceTile(face: $0) } } }
            }
            if failed, own.isEmpty { Failed(text: "YouTube Music 里没有这位的歌手页") { failed = false; Task { await load() } } }
        }.task { await load() }
    }

    @ViewBuilder private func releases(_ title: LocalizedStringKey, _ all: [Release]) -> some View {
        if !all.isEmpty { Shelve(title: title) { ForEach(all) { ReleaseTile(release: $0) } } }
    }

    private func load() async {
        guard page == nil else { return }
        do {
            var at = id
            if at == nil { let f: Found = try await Server.shared.get("api/catalog/search", ["q": name]); at = f.artists.first?.id }
            guard let at else { failed = true; return }
            let p: ArtistPage = try await Server.shared.get("api/catalog/artist", ["id": at])
            let own = Set(shelf.own(by: p.id, p.name).map(\.v))
            more = shelf.meet(p.songs).filter { !own.contains($0.v) }
            page = p
        } catch is CancellationError {} catch { failed = true }
    }
}

struct ReleaseTile: View {
    let release: Release
    @Environment(Way.self) private var way
    var body: some View {
        Button { way.open(.album(id: release.id, name: release.title)) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Cover(release.thumb, 136)
                Text(release.title).font(.zy(13.5)).foregroundStyle(Color.ink).lineLimit(1).padding(.top, 7)
                Text(release.year).font(.zy(12.5)).monospacedDigit().foregroundStyle(Color.ink3).padding(.top, 1)
            }.frame(width: 136, alignment: .leading)
        }.buttonStyle(Press())
    }
}

struct AlbumView: View {
    let id: String, name: String
    @State private var page: AlbumPage?
    @State private var songs: [Song] = []
    @State private var failed = false
    @Environment(Way.self) private var way

    var body: some View {
        Page(pushed: true) {
            VStack(alignment: .leading, spacing: 0) {
                Cover(songs.first?.c ?? "", 220).padding(.bottom, 20)
                Text(page?.title ?? name).h1()
                if let p = page, let s = songs.first {
                    let liked = songs.filter { Shelf.shared.isLiked($0) }.count
                    Button { if let a = s.a.first { way.open(.artist(id: a.id, name: a.name)) } } label: {
                        Text([s.artists, p.year].filter { !$0.isEmpty }.joined(separator: Say.comma)).font(.zy(16)).foregroundStyle(Color.ink2)
                    }.padding(.top, 6)
                    Text(liked > 0 ? "\(songs.count) 首，你喜欢 \(liked) 首" : "\(songs.count) 首").font(.zy(14)).foregroundStyle(Color.ink3).padding(.top, 3)
                }
                MainButton(title: "播放", glyph: .play) { Player.shared.play(songs, src: "station") }.padding(.top, 18).padding(.bottom, 12).opacity(songs.isEmpty ? 0.4 : 1).disabled(songs.isEmpty)
            }.padding(.horizontal, 20)
            SongList(songs: songs, numbered: true)
            if failed { Failed { failed = false; Task { await load() } } }
        }.task { await load() }
    }
    private func load() async {
        guard page == nil else { return }
        do {
            let p: AlbumPage = try await Server.shared.get("api/catalog/album", ["id": id])
            songs = Shelf.shared.meet(p.songs); page = p
        } catch is CancellationError {} catch { failed = true }
    }
}
