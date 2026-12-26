import SwiftUI

struct ArtistView: View {
    let id: String?, name: String
    @State private var page: ArtistPage?
    @State private var failed = false
    @State private var none = false          // YouTube Music has no page of them
    @State private var more: [Song] = []
    private var shelf: Shelf { .shared }
    @Environment(Way.self) private var way

    @Environment(\.plan) private var plan

    var body: some View {
        let own = shelf.own(by: page?.id ?? id ?? "", page?.name ?? name), title = page?.name ?? name, tall = min(plan.size.width, plan.size.height * 0.48)
        let face = page?.thumb ?? way.face[.artist(id: id, name: name)] ?? own.first?.c ?? ""
        Page(name: title, home: "artist:" + (id ?? name), pushed: true, cover: face, tall: tall, songs: own + more) {
            Poster(cover: face, tall: tall) {
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title).font(.zy(40, .bold)).tracking(-0.8).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.6).accessibilityAddTraits(.isHeader)
                        Text(own.isEmpty ? " " : "你喜欢 \(own.count) 首").font(.zy(14.5)).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    PlayDisc(songs: own + more, side: 60)
                }
            }
        } content: {
            if !own.isEmpty {
                Text("你喜欢的").h2().padding(.horizontal, 20).padding(.top, 26).padding(.bottom, 4)
                SongList(songs: own, mine: true)
            }
            if !more.isEmpty {
                Text(own.isEmpty ? "大家听得最多的" : "你还没喜欢过的").h2().padding(.horizontal, 20).padding(.top, own.isEmpty ? 26 : 36).padding(.bottom, 4)
                SongList(songs: Array(more.prefix(10)), all: more)
            }
            if let p = page {
                releases("专辑", p.releases.filter { $0.kind == "albums" })
                releases("单曲", p.releases.filter { $0.kind != "albums" })
                if !p.related.isEmpty { Shelve(title: "相近的歌手") { ForEach(p.related) { FaceTile(face: $0) } } }
            }
            if own.isEmpty { if none { Failed(text: "YouTube Music 里没有这位的歌手页") } else if failed { Failed { await load() } } }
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
            guard let at else { none = true; return }
            let p: ArtistPage = try await Server.shared.get("api/catalog/artist", ["id": at])
            let own = Set(shelf.own(by: p.id, p.name).map(\.v))
            let met = shelf.meet(p.songs).filter { !own.contains($0.v) }
            withAnimation(Move.quick) { more = met; page = p; failed = false }
        } catch is CancellationError {} catch { failed = true }
    }
}

struct ReleaseTile: View {
    let release: Release
    @Environment(Way.self) private var way
    var body: some View {
        Button { way.open(.album(id: release.id, name: release.title), grown: true, face: release.thumb) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Cover(release.thumb, 148, corner: 6).grows(.album(id: release.id, name: release.title), corner: 6)
                Text(release.title).font(.zy(14.5)).foregroundStyle(Color.ink).lineLimit(1).padding(.top, 7)
                Text(release.year).font(.zy(13)).monospacedDigit().foregroundStyle(Color.ink3).padding(.top, 1)
            }.frame(width: 148, alignment: .leading)
        }.buttonStyle(Press())
    }
}

struct AlbumView: View {
    let id: String, name: String
    @State private var page: AlbumPage?
    @State private var songs: [Song] = []
    @State private var failed = false
    @Environment(Way.self) private var way

    @Environment(\.plan) private var plan

    var body: some View {
        let side = min(plan.size.width - 120, plan.size.height * 0.34), title = page?.title ?? name, face = way.face[.album(id: id, name: name)] ?? songs.first?.c ?? ""
        Page(name: title, home: "album:" + id, pushed: true, cover: face, tall: plan.safe.top + side + 110, songs: songs) {
            VStack(alignment: .leading, spacing: 0) {
                Cover(face, side, corner: 8).shadow(color: .black.opacity(0.45), radius: 26, y: 14).frame(maxWidth: .infinity).padding(.top, plan.safe.top + 26).padding(.bottom, 26)
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title).font(.zy(29, .bold)).tracking(-0.5).foregroundStyle(Color.ink).lineLimit(2).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                        if let p = page, let s = songs.first {
                            let liked = songs.filter { Shelf.shared.isLiked($0) }.count
                            Button { if let a = s.a.first { way.open(.artist(id: a.id, name: a.name)) } } label: {
                                Text([s.artists, p.year].filter { !$0.isEmpty }.joined(separator: Say.comma)).font(.zy(16.5, .medium)).foregroundStyle(Color.ink).lineLimit(1)
                            }
                            Text(liked > 0 ? "\(songs.count) 首，你喜欢 \(liked) 首" : "\(songs.count) 首").font(.zy(14)).foregroundStyle(Color.ink2)
                        } else { Text(verbatim: " ").font(.zy(16.5)); Text(verbatim: " ").font(.zy(14)) }
                    }
                    Spacer(minLength: 0)
                    PlayDisc(songs: songs, side: 60)
                }
            }.padding(.horizontal, 20)
        } content: {
            SongList(songs: songs, numbered: true).padding(.top, 14)
            if failed { Failed { await load() } }
        }.task { await load() }
    }
    private func load() async {
        guard page == nil else { return }
        do {
            let p: AlbumPage = try await Server.shared.get("api/catalog/album", ["id": id])
            let met = Shelf.shared.meet(p.songs); withAnimation(Move.quick) { songs = met; page = p; failed = false }
        } catch is CancellationError {} catch { failed = true }
    }
}
