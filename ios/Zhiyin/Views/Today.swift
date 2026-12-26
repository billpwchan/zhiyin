import SwiftUI

struct TodayView: View {
    var whole = false
    @Environment(Way.self) private var way
    @State private var memories: [Mix.Memory] = []
    @State private var quiet: [Song] = []
    @State private var released: [Song] = []
    private var shelf: Shelf { .shared }

    var body: some View {
        let songs = shelf.today
        Page(pushed: whole) {
            head(songs)
            SongList(songs: whole ? songs : Array(songs.prefix(6)), kinds: shelf.kinds, all: songs, src: "station")
            if !whole {
                if songs.count > 6 {
                    Button { way.open(.today) } label: { Text("全部 \(songs.count) 首").font(.zy(15)).foregroundStyle(Color.ink2).padding(.horizontal, 20).frame(height: 44) }
                }
                if !memories.isEmpty {
                    Shelve(title: "往年的这几天，你喜欢上的") {
                        ForEach(memories) { m in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 7) {
                                    Text(verbatim: "\(m.year)").font(.zy(14, .medium)).foregroundStyle(Color.ink)
                                    Text(date(m)).font(.zy(13)).foregroundStyle(Color.ink3)
                                }.lineLimit(1)
                                SongCard(song: m.song, side: 136) { Player.shared.play(memories.map(\.song), at: memories.firstIndex { $0.id == m.id } ?? 0) }
                            }
                        }
                    }
                }
                cards("有一阵没听了", quiet)
                cards("你喜欢的歌手，今年的新歌", released)
            }
        }
        .task(id: "\(shelf.date)#\(shelf.stage)") { await arrange() }
        .refreshable { await shelf.refresh(force: true) }
    }

    @ViewBuilder private func cards(_ title: LocalizedStringKey, _ songs: [Song]) -> some View {
        if !songs.isEmpty {
            Shelve(title: title) { ForEach(songs) { s in SongCard(song: s, side: 136) { Player.shared.play(songs, at: songs.firstIndex(of: s) ?? 0) } } }
        }
    }

    private func date(_ m: Mix.Memory) -> String {
        (Day.date(String(format: "%04d-%02d-%02d", m.year, m.month, m.day)) ?? .now).formatted(.dateTime.month().day())
    }

    private func arrange() async {
        guard shelf.stage == .ready else { return }
        let now = Date.now, own = shelf.mine.filter { !shelf.isHidden($0) }
        memories = Mix.thisWeek(own, now)
        quiet = Mix.quiet(own, now, except: Set(shelf.today.map(\.v)))
        released = Mix.released(shelf.fresh(), own, now)
    }

    @ViewBuilder private func head(_ songs: [Song]) -> some View {
        let day = Day.date(shelf.date) ?? .now
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(day.formatted(.dateTime.month().day())).h1()
                Text(day.formatted(.dateTime.weekday(.wide))).font(.zy(31)).tracking(-0.3).foregroundStyle(Color.ink3)
                Spacer(minLength: 0)
                if !whole {
                    Button { way.settings = true } label: { GlyphView(.person, 24).foregroundStyle(Color.ink2).frame(width: 44, height: 44).contentShape(.rect) }
                        .buttonStyle(Press()).padding(.trailing, -10).accessibilityLabel(Text("账号与播放"))
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 10 }
                }
            }.lineLimit(1).minimumScaleFactor(0.7)
            let fresh = songs.filter { shelf.kinds[$0.v] == "new" }.count
            Text("\(songs.count) 首，\(span(songs.reduce(0) { $0 + ($1.d > 0 ? $1.d : 230) }))，\(fresh) 首新的").font(.zy(15)).foregroundStyle(Color.ink2).padding(.top, 5)
            HStack(spacing: 10) {
                MainButton(title: "播放", glyph: .play) { Player.shared.play(songs, src: "station") }
                if let p = shelf.playlist {
                    MainButton(title: "YouTube Music", glyph: .out, strong: false) { UIApplication.shared.open(URL(string: "https://music.youtube.com/playlist?list=\(p)")!) }
                }
            }.padding(.top, 18).padding(.bottom, 16)
        }.padding(.horizontal, 20).opacity(songs.isEmpty ? 0 : 1)
    }

    private func span(_ s: Double) -> String { Duration.seconds((s / 60).rounded() * 60).formatted(.units(allowed: [.hours, .minutes], width: Say.chinese ? .wide : .abbreviated)) }
}
