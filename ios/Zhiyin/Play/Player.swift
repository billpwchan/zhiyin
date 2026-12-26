import Foundation
import Observation
import UIKit

/// One queue, one song. Lists hand it their songs in the order they show them.
@Observable
final class Player {
    static let shared = Player()

    private(set) var queue: [Song] = []
    private(set) var index = 0
    private(set) var playing = false
    private(set) var elapsed = 0.0
    private(set) var length = 0.0
    private(set) var words: Words?
    private(set) var wordsFor = ""
    var notice: Notice?
    var isOpen = false                       // the whole-screen player
    private(set) var video = false           // YouTube is showing its picture
    /// YouTube's window takes the sleeve's place while it plays, at the size YouTube asks for.
    var needsWindow: Bool { source == .youtube && playing }
    private(set) var source: Source

    struct Notice: Identifiable, Equatable {
        let id = UUID()
        let text: String
        var undo: (() -> Void)?
        init(text: String, undo: (() -> Void)?) { self.text = text; self.undo = undo }
        static func == (a: Notice, b: Notice) -> Bool { a.id == b.id }
    }

    var current: Song? { queue.indices.contains(index) ? queue[index] : nil }
    /// The song to mark in a list: what waits in the player before anything was pressed isn't it.
    var marked: Song? { started ? current : nil }
    var upcoming: ArraySlice<Song> { index + 1 < queue.count ? queue[(index + 1)...] : [] }

    @ObservationIgnored private var engines: [Source: any Engine] = [:]
    @ObservationIgnored private var clock: Timer?
    @ObservationIgnored private var fails = 0
    @ObservationIgnored private var began: (song: Song, src: String)?   // the listen being timed
    @ObservationIgnored private var due: String?                         // pressed and not sounding yet: how it was chosen
    @ObservationIgnored private var seen = (at: 0.0, when: Date.now)     // where the song was when we last looked
    @ObservationIgnored private let shelf = Shelf.shared
    @ObservationIgnored private var from = 0.0                           // where the song goes on when it is pressed
    @ObservationIgnored private var kept = Date.distantPast
    private(set) var started = false                                     // the engine holds the current song

    var youtube: YouTube { engine(.youtube) as! YouTube }

    init() {
        source = Source(rawValue: UserDefaults.standard.string(forKey: "source") ?? "") ?? .youtube
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Player.shared.tick() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Player.shared.keep() }
        }
    }

    private func engine(_ s: Source) -> any Engine {
        if let e = engines[s] { return e }
        let e: any Engine = s == .apple ? AppleMusic() : YouTube()
        e.tell = { [weak self] in self?.heard($0, from: s) }
        engines[s] = e
        return e
    }
    private var now: any Engine { engine(source) }

    func use(_ s: Source) {
        guard s != source else { return }
        let was = playing, at = elapsed
        finish("stop")
        now.stop()
        source = s
        UserDefaults.standard.set(s.rawValue, forKey: "source")
        guard current != nil else { return }
        load(play: was, src: "resume", at: at)
    }

    /// Apple Music plays only for a subscriber who said yes; whoever can't is told why and stays where they were.
    @discardableResult
    func choose(_ s: Source) async -> AppleMusic.Door? {
        guard s == .apple else { use(s); return nil }
        let door = await AppleMusic.ask()
        if door == .open { use(s) } else { sayNo(door) }
        return door
    }
    private func sayNo(_ d: AppleMusic.Door) {
        say(d == .noSubscription ? String(localized: "这个 Apple 账号还没有订阅") : String(localized: "还没有允许知音使用 Apple Music"))
    }

    // MARK: what the listener does

    func play(_ list: [Song], at i: Int = 0, src: String = "pick") {
        guard list.indices.contains(i) else { return }
        if list[i] == current, started { return toggle() }
        finish("stop")
        let s = list[i]
        queue = list.filter { $0 == s || !shelf.isHidden($0) }
        index = queue.firstIndex(of: s) ?? 0
        fails = 0
        load(play: true, src: src)
    }

    /// Something to press when the app opens: the song they left, or today's list. Until something is pressed the list
    /// follows the day.
    func ready(_ list: [Song]) {
        guard !started, from == 0 else { return }
        if let k = Kept.read() {
            queue = k.songs.map { shelf.songs[$0.v] ?? $0 }; index = k.index; from = k.at
        } else {
            guard !list.isEmpty, queue != list else { return }
            queue = list; index = 0
        }
        elapsed = from; length = current?.d ?? 0
        Task { await fetchWords() }
    }
    /// Today's list from its first song, whatever was on.
    func playToday(_ list: [Song]) {
        guard !list.isEmpty, !(playing && current == list[0]) else { return }
        started = false
        play(list, src: "station")
    }
    /// Somebody else may hold this phone next.
    func clear() {
        finish("stop")
        if started { now.stop() }
        set(playing: false)
        queue = []; index = 0; started = false; from = 0; elapsed = 0; length = 0; words = nil; wordsFor = ""; isOpen = false
        Kept.forget()
    }
    private func keep() {
        guard started, queue.indices.contains(index) else { return }
        kept = .now
        Kept(queue, index, elapsed).write()
    }

    func toggle() {
        guard current != nil else { return }
        if !started { return load(play: true, src: "resume", at: from) }
        if playing { now.pause(); set(playing: false) } else { if began == nil, due == nil { due = "resume" }; now.play(); set(playing: true) }
    }

    func next() { fails = 0; step(1, src: "next") }
    func previous() {
        if elapsed > 4 || index == 0 { log("replay"); return seek(0) }
        finish("stop"); index -= 1; fails = 0
        load(play: true, src: "prev")
    }
    func jump(to i: Int) {
        guard queue.indices.contains(i), i != index else { return }
        finish("stop"); index = i; fails = 0
        load(play: true, src: "pick")
    }
    func seek(_ t: Double) { elapsed = t; seen = (t, .now); if started { now.seek(t) } else { from = t } }

    func putNext(_ s: Song) {
        guard let c = current else { return play([s]) }
        if s != c {
            queue.removeAll { $0 == s }
            index = queue.firstIndex(of: c) ?? index
        }
        queue.insert(s, at: min(index + 1, queue.count))
        now.follow(Array(upcoming))
        say(String(localized: "下一首放《\(s.name)》"))
    }
    func drop(_ offsets: IndexSet) {
        let from = index + 1
        queue.remove(atOffsets: IndexSet(offsets.map { $0 + from }))
        now.follow(Array(upcoming))
    }
    func move(_ from: IndexSet, _ to: Int) {
        let base = index + 1
        queue.move(fromOffsets: IndexSet(from.map { $0 + base }), toOffset: to + base)
        now.follow(Array(upcoming))
    }

    /// Not this one: on to the next, with a way back.
    func refuse() {
        guard let s = current else { return }
        let list = queue, at = index, theirs = shelf.isLiked(s)
        shelf.hide(s, true)
        step(1, src: "next")
        let mine = queue
        queue = mine.enumerated().filter { $0.offset <= index || $0.element != s }.map(\.element)
        say(theirs ? String(localized: "《\(s.name)》先不放了") : String(localized: "《\(s.name)》不再推荐")) { [weak self] in
            guard let self else { return }
            shelf.hide(s, false)
            finish("stop"); queue = list; index = at
            load(play: true, src: "pick")
        }
    }

    /// The same, said of any song in a list: it leaves what is coming too.
    func dismiss(_ s: Song) {
        if s == current, started { return refuse() }
        let list = queue, c = current, theirs = shelf.isLiked(s)
        shelf.hide(s, true)
        if s == c {                                  // waiting there, never pressed
            queue.remove(at: index); index = min(index, max(0, queue.count - 1))
            from = 0; elapsed = 0; length = current?.d ?? 0
            Task { await fetchWords() }
        } else if queue.contains(s) {
            queue.removeAll { $0 == s }; index = c.flatMap { queue.firstIndex(of: $0) } ?? 0
            if started { now.follow(Array(upcoming)) }
        }
        say(theirs ? String(localized: "《\(s.name)》先不放了") : String(localized: "《\(s.name)》不再推荐")) { [weak self] in
            guard let self else { return }
            shelf.hide(s, false)
            guard let c, current == c || s == c && !started, let i = list.firstIndex(of: c) else { return }
            queue = list; index = i; length = started ? length : c.d
            if started { now.follow(Array(upcoming)) }
        }
    }

    func say(_ text: String, undo: (() -> Void)? = nil) { notice = Notice(text: text, undo: undo) }

    // MARK: moving on

    private func step(_ n: Int, src: String) {
        if src == "auto" { finish("done") } else { finish(elapsed >= heardAt ? "left" : "skip") }
        if index + n >= queue.count { extend() }
        guard index + n < queue.count else { set(playing: false); return }
        index += n
        load(play: true, src: src)
    }
    private func extend() {
        guard let last = current else { return }
        queue += Mix.onward(last, shelf.mine.filter { !shelf.isHidden($0) }, used: Set(queue.map(\.v)))
    }
    private var heardAt: Double { min(30, (length > 0 ? length : 60) / 2) }

    private func load(play: Bool, src: String, at: Double = 0) {
        guard let s = current else { return }
        started = true; video = false; from = 0
        elapsed = at; length = s.d; seen = (at, .now)
        if upcoming.count < (source == .apple ? AppleMusic.deep : 2) { extend() }
        now.start(s, at: at, next: Array(upcoming), play: play)
        set(playing: play)
        due = play ? src : nil
        Task { await fetchWords() }
    }

    private func heard(_ e: Event, from s: Source) {
        guard s == source else { return }
        switch e {
        case .playing:
            fails = 0; video = s == .youtube
            if let c = current, began == nil { begin(c, due ?? "resume") }
            due = nil; seen = (now.time, .now)
            set(playing: true)
        case .paused: set(playing: false)
        case .ended: step(1, src: "auto")
        case .moved(let v):
            guard v != current?.v, let i = queue[index...].firstIndex(where: { $0.v == v }) ?? queue.firstIndex(where: { $0.v == v }) else { return }
            passed(to: i)
            index = i; elapsed = now.time; length = queue[i].d; seen = (elapsed, .now)
            begin(queue[i], "auto")
            if upcoming.count < AppleMusic.deep { extend() }
            now.follow(Array(upcoming))
            Task { await fetchWords() }
        case .missing:
            say(String(localized: "Apple Music 里没有《\(current?.name ?? "")》，换下一首"))
            began = nil; due = nil; pass()
        case .failed(let code): failed(code)
        }
    }

    /// The engine went on by itself, perhaps several songs while this app slept. What there was time for was heard out.
    private func passed(to i: Int) {
        var left = playing ? Date.now.timeIntervalSince(seen.when) : 0
        let rest = max(0, (length > 0 ? length : 230) - seen.at), at = seen.at + left
        if left >= rest - 8 { finish("done") } else { elapsed = max(elapsed, min(at, length)); finish(elapsed >= heardAt ? "left" : "skip") }
        left -= rest
        guard i > index + 1 else { return }
        for s in queue[(index + 1) ..< i] {
            left -= s.d
            guard s.d > 0, left > -10 else { return }
            elapsed = 0; begin(s, "auto"); length = s.d; finish("done")
        }
    }

    private func pass() {
        fails += 1
        guard fails < 5, index + 1 < queue.count else { set(playing: false); fails = 0; started = false; from = 0; elapsed = 0; return }
        index += 1
        load(play: true, src: "auto")
    }

    private func failed(_ code: Int) {
        guard let s = current else { return }
        began = nil; due = nil
        if [100, 101, 150].contains(code) {
            Task {
                nonisolated struct Told: Decodable, Sendable { let drop: [String]? }
                let r: Told? = try? await Server.shared.post("api/play", ["vid": s.v, "ev": "error", "pos": 0, "title": s.t, "artist": s.artist, "code": code])
                guard let out = r?.drop.map(Set.init), !out.isEmpty else { return }
                let here = current
                queue = queue.enumerated().filter { $0.offset <= index || !out.contains($0.element.v) }.map(\.element)
                index = here.flatMap { queue.firstIndex(of: $0) } ?? index
            }
        }
        if fails >= 4 || code < 0 {
            from = elapsed; set(playing: false); fails = 0; started = false
            if code == -3 { Task { sayNo(await AppleMusic.door()) }; return }
            return say(code == -2 ? String(localized: "没有连上 Apple Music，稍后再试") : String(localized: "YouTube 现在不给你的网络放歌，换个网络再试"))
        }
        say(String(localized: "《\(s.name)》在你那里放不了，换下一首"))
        Task { try? await Task.sleep(for: .milliseconds(900)); if current == s { pass() } }
    }

    // MARK: the clock and the listening log (the server learns from how a song ended)

    private func set(playing on: Bool) {
        playing = on
        if !on { video = false; keep() }
        clock?.invalidate(); clock = nil
        if on {
            clock = .scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in MainActor.assumeIsolated { Player.shared.tick() } }
        }
    }
    private func tick() {
        guard started else { return }
        elapsed = now.time
        if playing { seen = (elapsed, .now) }
        if now.length > 0 { length = now.length }
        if playing, Date.now.timeIntervalSince(kept) > 8 { keep() }
    }

    private func begin(_ s: Song, _ src: String) {
        began = (s, src)
        var more: [String: Any?] = ["src": src, "dur": s.d > 0 ? s.d : nil, "fit": s.f]
        if shelf.isLiked(s) { more["kind"] = "fav" }
        log("start", at: elapsed, more)
    }
    private func finish(_ ev: String) {
        due = nil
        guard began != nil else { return }
        log(ev, at: ev == "done" ? length : elapsed, ["dur": length > 0 ? length : nil])
        began = nil
    }
    private func log(_ ev: String, at: Double? = nil, _ more: [String: Any?] = [:]) {
        guard let s = began?.song ?? current else { return }
        let body = ["vid": s.v, "via": source.rawValue, "lane": s.lanes.first, "ev": ev, "pos": (at ?? elapsed).rounded(), "title": s.t, "artist": s.artist,
                    "vis": UIApplication.shared.applicationState == .active ? "visible" : "hidden"].merging(more) { $1 }
        Task { let _: Nothing? = try? await Server.shared.post("api/play", body) }
    }

    // MARK: words

    func fetchWords() async {
        guard let s = current, wordsFor != s.v else { return }
        words = nil; wordsFor = s.v
        let q = ["vid": s.v, "t": s.t, "a": s.a.map(\.name).joined(separator: "|"), "al": s.al?.name ?? "", "d": String(Int(s.d))]
        let w: Words? = try? await Server.shared.get("api/lyrics", q)
        guard wordsFor == s.v else { return }
        words = w ?? Words(from: [])
    }
    /// The line being sung.
    var line: Int? {
        guard let w = words, w.timed, let ls = w.lines else { return nil }
        return ls.lastIndex { $0.t <= elapsed + 0.25 }
    }
}

/// What was playing, for the next time the app opens within half a day.
nonisolated struct Kept: Codable, Sendable {
    let songs: [Song], index: Int, at: Double, when: Date

    init(_ queue: [Song], _ index: Int, _ at: Double, when: Date = .now) {
        let first = max(0, index - 20), last = min(queue.count, index + 40)
        songs = queue[first ..< last].map { var s = $0; s.z = nil; return s }
        self.index = index - first
        self.at = at.rounded()
        self.when = when
    }
    private static let file = URL.applicationSupportDirectory.appending(path: "queue.json")
    func write() {
        guard let d = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: Self.file, options: .atomic)
    }
    static func read(now: Date = .now) -> Kept? {
        guard let d = try? Data(contentsOf: file), let k = try? JSONDecoder().decode(Kept.self, from: d) else { return nil }
        return k.songs.indices.contains(k.index) && now.timeIntervalSince(k.when) < 12 * 3600 ? k : nil
    }
    static func forget() { try? FileManager.default.removeItem(at: file) }
}

extension Words { init(from lines: [Line]) { found = false; self.lines = lines } }
