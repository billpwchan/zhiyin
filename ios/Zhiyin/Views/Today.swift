import SwiftUI

struct TodayView: View {
    @Environment(Way.self) private var way
    @Environment(\.plan) private var plan
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var memories: [Mix.Memory] = []
    @State private var quiet: [Song] = []
    @State private var released: [Song] = []
    @State private var whole = false
    @AppStorage("met") private var met = ""          // the last day whose list they saw being laid out
    @State private var laid = true
    private var shelf: Shelf { .shared }
    private var home: String { "today:" + shelf.date }
    private static let first = 8

    var body: some View {
        let songs = shelf.today.filter { !shelf.isHidden($0) }, tall = min(plan.size.width * 1.06, plan.size.height * 0.5)
        let day = Day.date(shelf.date) ?? .now, date = day.formatted(.dateTime.month().day())
        Page(name: date, home: home, cover: songs.first?.c ?? "", tall: tall, songs: songs, again: { await shelf.refresh(force: true) }) {
            if !songs.isEmpty { head(songs, day, date, tall) }
        } content: {
            if !songs.isEmpty {
                list(songs)
                if !memories.isEmpty {
                    Shelve(title: "往年的这几天，你喜欢上的") {
                        ForEach(memories) { m in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 7) {
                                    Text(verbatim: "\(m.year)").font(.zy(14, .semibold)).foregroundStyle(Color.ink)
                                    Text(self.date(m)).font(.zy(13)).foregroundStyle(Color.ink2)
                                }.lineLimit(1)
                                SongCard(song: m.song, side: 148) { Player.shared.play(memories.map(\.song), at: memories.firstIndex { $0.id == m.id } ?? 0, home: "past") }
                            }
                        }
                    }
                }
                cards("有一阵没听了", quiet, "quiet")
                cards("你喜欢的歌手，今年的新歌", released, "released")
            }
        }
        .task(id: "\(shelf.date)#\(shelf.stage)") { await arrange() }
        .onChange(of: shelf.date, initial: true) { lay() }
    }

    private func head(_ songs: [Song], _ day: Date, _ date: String, _ tall: CGFloat) -> some View {
        // the first sleeve that is a sleeve, not a frame of a video
        Poster(cover: (songs.first { $0.c.contains("googleusercontent") } ?? songs[0]).c, tall: tall) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(day.formatted(.dateTime.weekday(.wide))).font(.zy(17, .medium)).foregroundStyle(.white.opacity(0.8))
                    Text(date).font(.zy(42, .bold)).tracking(-0.8).foregroundStyle(.white).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                    let fresh = songs.filter { shelf.kinds[$0.v] == "new" }.count
                    let at = Player.shared.place(in: songs, of: home)
                    Text(at > 0 ? "\(songs.count) 首，听到第 \(at + 1) 首" : "\(songs.count) 首，\(span(songs.reduce(0) { $0 + ($1.d > 0 ? $1.d : 230) }))，\(fresh) 首新的").monospacedDigit().contentTransition(.numericText()).animation(Move.quick, value: at).font(.zy(14.5)).foregroundStyle(.white.opacity(0.72))
                }.lineLimit(1)
                Spacer(minLength: 0)
                PlayDisc(songs: songs, side: 64)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button { way.settings = true } label: { GlyphView(.person, 21, pen: 2).foregroundStyle(.white).frame(width: 38, height: 38).background(.black.opacity(0.34), in: .circle).frame(width: 48, height: 48).contentShape(.rect) }
                .buttonStyle(Press(scale: 0.88)).padding(.top, plan.safe.top).padding(.trailing, 10).accessibilityLabel(Text("账号与播放"))
        }
    }

    @ViewBuilder private func list(_ songs: [Song]) -> some View {
        let shown = whole ? songs : Array(songs.prefix(Self.first))
        LazyVStack(spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.v) { i, s in
                SongRow(song: s, tag: shelf.kinds[s.v] == "new" ? "新" : shelf.kinds[s.v] == "again" ? "再听" : nil) { Player.shared.play(songs, at: songs.firstIndex(of: s) ?? i, src: "station", home: home) }
                    .opacity(laid ? 1 : 0).offset(y: laid ? 0 : 26).animation(Move.stage.delay(Double(min(i, 8)) * 0.045), value: laid)
                    .transition(.gone)
            }
        }.padding(.horizontal, 20).padding(.top, 14).animation(Move.step, value: shown.map(\.v))
        if songs.count > Self.first, !whole {
            Button { Bump.step(); withAnimation(Move.stage) { whole = true } } label: {
                HStack(spacing: 6) { Text("全部 \(songs.count) 首").font(.zy(15.5, .medium)); GlyphView(.down, 15, pen: 2.4) }.foregroundStyle(Color.ink)
                    .frame(maxWidth: .infinity).frame(height: 46).background(Color.fill, in: .rect(cornerRadius: 11)).padding(.horizontal, 20)
            }.buttonStyle(Press()).padding(.top, 10)
        }
    }

    @ViewBuilder private func cards(_ title: LocalizedStringKey, _ songs: [Song], _ home: String) -> some View {
        if !songs.isEmpty {
            Shelve(title: title) { ForEach(songs) { s in SongCard(song: s, side: 148) { Player.shared.play(songs, at: songs.firstIndex(of: s) ?? 0, home: home) } } }
        }
    }

    /// The first time a day's list is seen, it is laid out song by song.
    private func lay() {
        guard !shelf.date.isEmpty, shelf.date != met else { return }
        whole = false
        if !met.isEmpty || !shelf.today.isEmpty, !still { Move.still { laid = false }; Task { try? await Task.sleep(for: .milliseconds(140)); laid = true } }
        met = shelf.date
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

    private func span(_ s: Double) -> String { Duration.seconds((s / 60).rounded() * 60).formatted(.units(allowed: [.hours, .minutes], width: Say.chinese ? .wide : .abbreviated)) }
}
