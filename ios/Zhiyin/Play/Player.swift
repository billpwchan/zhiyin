import Foundation
import Observation
import UIKit

/// One queue, one song. Lists hand it their songs in the order they show them.
@Observable
final class Player {
    static let shared = Player()

    private(set) var queue: [Song] = []
    private(set) var index = 0
    private(set) var list = 0                // which list this is, counted: a song of another one is not the neighbour of this one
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
    var asking = false                       // the page that asks what should play is up
    var loop = false { didSet { now.loop(loop) } }      // this song again and again
    private(set) var waking = false          // pressed, and nothing sounds yet
    private(set) var waits = false           // and for so long that it has to be said
    /// What moves with the music moves only while there is some.
    var sounding: Bool { playing && !waking }
    @ObservationIgnored private var moved = (at: 0.0, when: Date.distantPast)    // when the song was last seen going on
    private(set) var handing = false         // on its way to YouTube Music

    struct Notice: Identifiable, Equatable {
        let id = UUID()
        let text: String, label: String
        var undo: (() -> Void)?                  // the way back, or on
        init(text: String, label: String = String(localized: "撤销"), undo: (() -> Void)?) { self.text = text; self.label = label; self.undo = undo }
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
    @ObservationIgnored private var seen = (at: 0.0, when: Date.distantPast)     // where the song was when we last looked
    @ObservationIgnored private let shelf = Shelf.shared
    @ObservationIgnored private var from = 0.0                           // where the song goes on when it is pressed
    @ObservationIgnored private var kept = Date.distantPast
    private(set) var decided: Bool                        // they have said what plays the songs
    @ObservationIgnored private var after: (src: String, at: Double)?    // what was pressed before they were asked
    @ObservationIgnored private var cut: (v: String, when: Date)?        // YouTube was sounding when the app went away
    private(set) var started = false                                     // the engine holds the current song
    private(set) var seated = false                                      // YouTube's page has its place on the screen, seen or not

    var youtube: YouTube { engine(.youtube) as! YouTube }

    /// Tests give it other engines, another clock, and read its log.
    @ObservationIgnored var wall: () -> Date = { .now }
    @ObservationIgnored var record: ([String: (any Sendable)?]) -> Void = { body in Task { let _: Nothing? = try? await Server.shared.post("api/play", body) } }

    init(_ given: [Source: any Engine] = [:]) {
        let said = UserDefaults.standard.string(forKey: "source").flatMap(Source.init)
        source = said ?? .youtube
        decided = said != nil || !given.isEmpty
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(); self?.back() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.leaving() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keep() }
        }
        for (s, e) in given { fit(e, s) }
    }

    private func engine(_ s: Source) -> any Engine {
        if let e = engines[s] { return e }
        switch s { case .apple: return fit(AppleMusic(), s); case .music: return fit(Elsewhere(), s); case .youtube: return fit(YouTube(), s) }
    }
    @discardableResult
    private func fit(_ e: any Engine, _ s: Source) -> any Engine {
        e.tell = { [weak self] in self?.heard($0, from: s) }
        engines[s] = e
        return e
    }
    private var now: any Engine { engine(source) }

    private func leaving() { cut = source == .youtube && playing ? current.map { ($0.v, .now) } : nil }
    /// YouTube has to stop when the app is left. Back soon, the song goes on by itself; either way they hear of the other way once in a while.
    private func back() {
        guard let c = cut, source == .youtube, current?.v == c.v, !playing else { cut = nil; return }
        cut = nil
        let away = Date.now.timeIntervalSince(c.when)
        if started, away < 180 { now.play(); set(playing: true) }
        let told = UserDefaults.standard.integer(forKey: "told.away")
        guard away > 6, told < 2 else { return }
        UserDefaults.standard.set(told + 1, forKey: "told.away")
        notice = Notice(text: String(localized: "离开知音，YouTube 窗口就停"), label: String(localized: "锁屏也放")) { [weak self] in self?.asking = true }
    }

    /// What was pressed before they were asked goes on now.
    private func resume(_ s: Source) {
        decided = true
        UserDefaults.standard.set(s.rawValue, forKey: "source")
        guard let a = after else { return }
        after = nil
        load(play: true, src: a.src, at: a.at)
    }

    /// Over to YouTube Music, from this song on and from where it is: that app goes on with the screen locked, for those who
    /// pay YouTube for it.
    func handOver() {
        guard let s = current, !handing else { return }
        let list = [s] + upcoming.prefix(49), at = elapsed, day = shelf.playlist.flatMap { shelf.today.contains(s) && queue.starts(with: shelf.today) ? $0 : nil }
        if playing { toggle() }
        handing = true
        Task {
            let u = await Handing.link(list, at: at, daily: day)
            handing = false
            await UIApplication.shared.open(u)
        }
    }

    func use(_ s: Source) {
        guard s != source else { return resume(s) }
        let was = playing, at = elapsed
        finish("stop")
        now.stop()
        source = s
        if after != nil { return resume(s) }
        decided = true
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
        switch d {
        case .noSubscription: say(String(localized: "这个 Apple 账号还没有订阅"))
        case .unknown: say(String(localized: "没有连上 Apple Music，稍后再试"))
        default: say(String(localized: "还没有允许知音使用 Apple Music"))
        }
    }

    // MARK: what the listener does

    func play(_ list: [Song], at i: Int = 0, src: String = "pick") {
        guard list.indices.contains(i) else { return }
        if list[i] == current, started { return toggle() }
        finish("stop")
        let s = list[i]
        self.list += 1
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
            self.list += 1; queue = k.songs.map { shelf.songs[$0.v] ?? $0 }; index = k.index; from = k.at
        } else {
            guard !list.isEmpty, queue != list else { return }
            self.list += 1; queue = list; index = 0
        }
        elapsed = from; length = current?.d ?? 0
        Task { await fetchWords() }
    }
    /// YouTube's page takes a while to come the first time. It is fetched before anything is pressed, so a press is answered at once.
    func warm() {
        guard source == .youtube, decided, !started, let s = current else { return }
        seated = true
        youtube.warm(s, at: from)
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
        queue = []; index = 0; started = false; from = 0; after = nil; cut = nil; loop = false; elapsed = 0; length = 0; words = nil; wordsFor = ""; isOpen = false; notice = nil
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
        load(play: source != .music, src: "prev")
    }
    func jump(to i: Int) {
        guard queue.indices.contains(i), i != index else { return }
        finish("stop"); index = i; fails = 0
        load(play: true, src: "pick")
    }
    func seek(_ t: Double) { elapsed = t; seen = (t, wall()); if started { now.seek(t) } else { from = t } }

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
    /// What comes next in another order, each song still near the one before it.
    func shuffle() {
        let rest = Array(upcoming), was = queue, c = current
        guard rest.count > 1 else { return }
        queue = Array(queue.prefix(index + 1)) + Mix.ordered(rest, first: c, limit: 999).filter { $0 != c }
        if started { now.follow(Array(upcoming)) }
        notice = Notice(text: String(localized: "后面的换了个顺序")) { [weak self] in
            guard let self, current == c else { return }
            queue = was
            if started { now.follow(Array(upcoming)) }
        }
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

    private func step(_ n: Int, src: String, play: Bool = true) {
        if src == "auto" { finish("done") } else { finish(elapsed >= heardAt ? "left" : "skip") }
        if index + n >= queue.count { extend() }
        guard index + n < queue.count else {     // nothing left to go on to
            if src == "auto" { started = false; from = 0; elapsed = 0 } else { now.pause() }
            return set(playing: false)
        }
        index += n
        load(play: play && source != .music, src: src)       // going along the list doesn't call the other app each time
    }
    private func extend() {
        guard let last = current else { return }
        queue += Mix.onward(last, shelf.mine.filter { !shelf.isHidden($0) }, used: Set(queue.map(\.v)))
    }
    private var heardAt: Double { min(30, (length > 0 ? length : 60) / 2) }

    private func load(play: Bool, src: String, at: Double = 0) {
        guard let s = current else { return }
        if play, !decided {                       // the first song of all: what should play it?
            after = (src, at); started = false; from = at; elapsed = at; length = s.d
            asking = true
            return
        }
        if source == .music {                     // that app plays it; here the list waits at the same song
            started = false; from = at; elapsed = at; length = s.d; set(playing: false)
            Task { await fetchWords() }
            return play ? handOver() : ()
        }
        started = true; video = false; from = 0; waking = play; if source == .youtube { seated = true }
        elapsed = at; length = s.d; seen = (at, wall())
        if upcoming.count < (source == .apple ? AppleMusic.deep : 2) { extend() }
        now.start(s, at: at, next: Array(upcoming), play: play); if loop { now.loop(true) }
        set(playing: play)
        due = play ? src : nil
        Task { await fetchWords() }
    }

    private func heard(_ e: Event, from s: Source) {
        guard s == source else { return }
        switch e {
        case .playing:
            fails = 0; video = s == .youtube; waking = false
            if let c = current, began == nil { begin(c, due ?? "resume") }
            due = nil; seen = (now.time, wall())
            set(playing: true)
        case .paused: set(playing: false)
        case .ended where loop && s == .youtube && current != nil:
            finish("done"); due = "loop"; now.seek(0); now.play()
        case .ended(let past):
            // found out long after, when the app is opened again: what comes next waits to be pressed
            let idle = s == .apple ? passed(past) : 0
            step(1, src: "auto", play: idle < 30)
        case .moved(let v, let past):
            passed(past)
            // a song that was taken off the list, and was handed over before: on to what should have come
            guard let i = queue[index...].firstIndex(where: { $0.v == v }) ?? queue.firstIndex(where: { $0.v == v }) else { return step(1, src: "auto") }
            index = i; elapsed = now.time; length = queue[i].d; seen = (elapsed, wall())
            begin(queue[i], "auto")
            if upcoming.count < AppleMusic.deep { extend() }
            now.follow(Array(upcoming))
            Task { await fetchWords() }
        case .missing:
            let name = current?.name ?? ""
            began = nil; due = nil
            say(pass(15) ? String(localized: "Apple Music 里没有《\(name)》，换下一首") : String(localized: "Apple Music 里没有这几首"))
        case .failed(let code): failed(code)
        }
    }

    /// The engine went on by itself, perhaps over several songs while this app slept. What there was time for was heard out.
    /// Says how long it has been silent since.
    @discardableResult
    private func passed(_ past: [String]) -> Double {
        var left = playing ? wall().timeIntervalSince(seen.when) : 0
        let whole = length > 0 ? length : 230, rest = max(0, whole - seen.at)
        if left >= rest - 8 { finish("done") } else { elapsed = min(whole, seen.at + left); finish(elapsed >= heardAt ? "left" : "skip") }
        left -= rest
        for v in past {
            guard let i = queue.firstIndex(where: { $0.v == v }), queue[i].d > 0 else { continue }
            left -= queue[i].d
            guard left > -10 else { return 0 }
            index = i; elapsed = 0; length = queue[i].d
            begin(queue[i], "auto"); finish("done")
        }
        return max(0, left)
    }

    /// Over a song that can't be played. After too many in a row it stops.
    @discardableResult
    private func pass(_ most: Int) -> Bool {
        fails += 1
        guard fails < most, index + 1 < queue.count else { set(playing: false); fails = 0; started = false; from = 0; elapsed = 0; return false }
        index += 1
        load(play: playing, src: "auto")
        return true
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
            return say(code == -2 ? String(localized: "没有连上 Apple Music，稍后再试") : code == -1 ? String(localized: "没有连上 YouTube，换个网络再试")
                       : String(localized: "YouTube 现在不给你的网络放歌，换个网络再试"))
        }
        say(String(localized: "《\(s.name)》在你那里放不了，换下一首"))
        Task { try? await Task.sleep(for: .milliseconds(900)); if current == s, started { pass(5) } }
    }

    // MARK: the clock and the listening log (the server learns from how a song ended)

    private func set(playing on: Bool) {
        playing = on
        moved = (elapsed, wall()); if waits { waits = false }
        UIApplication.shared.isIdleTimerDisabled = on && source == .youtube      // the screen going dark would stop it
        if !on { video = false; waking = false; keep() }
        clock?.invalidate(); clock = nil
        if on {
            clock = .scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        }
    }
    func tick() {
        guard started else { return }
        now.look()                               // first: a song may have ended since
        guard started else { return }
        elapsed = now.time
        if playing {
            seen = (elapsed, wall())
            // an engine that says it plays may still be waiting for the network: only a clock that goes on is music
            if abs(elapsed - moved.at) > 0.01 { moved = (elapsed, wall()); if waits { waits = false; waking = false } }
            else if !waits, wall().timeIntervalSince(moved.when) > 0.9 { waits = true; waking = true }
        }
        if now.length > 0 { length = now.length }
        if playing, Date.now.timeIntervalSince(kept) > 8 { keep() }
    }

    private func begin(_ s: Song, _ src: String) {
        began = (s, src)
        var more: [String: (any Sendable)?] = ["src": src, "dur": s.d > 0 ? s.d : nil, "fit": s.f]
        if shelf.isLiked(s) { more["kind"] = "fav" }
        log("start", at: elapsed, more)
    }
    private func finish(_ ev: String) {
        due = nil
        guard began != nil else { return }
        log(ev, at: ev == "done" ? length : elapsed, ["dur": length > 0 ? length : nil])
        began = nil
    }
    private func log(_ ev: String, at: Double? = nil, _ more: [String: (any Sendable)?] = [:]) {
        guard let s = began?.song ?? current else { return }
        let body: [String: (any Sendable)?] = ["vid": s.v, "via": source.rawValue, "lane": s.lanes.first, "ev": ev, "pos": (at ?? elapsed).rounded(), "title": s.t, "artist": s.artist,
                    "vis": UIApplication.shared.applicationState == .active ? "visible" : "hidden"].merging(more) { $1 }
        record(body)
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

/// Nothing sounds here: another app has the list.
private final class Elsewhere: Engine {
    var tell: ((Event) -> Void)?
    let time = 0.0, length = 0.0
    func start(_ s: Song, at: Double, next: [Song], play: Bool) {}
    func follow(_ next: [Song]) {}
    func play() {}
    func pause() {}
    func seek(_ t: Double) {}
    func stop() {}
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
