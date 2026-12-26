import Foundation
import Network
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
    private(set) var missed = false          // the words could not be asked for
    var notice: Notice?
    var isOpen = false                       // the whole-screen player
    private(set) var video = false           // YouTube is showing its picture
    /// YouTube's window takes the sleeve's place while it plays, at the size YouTube asks for.
    var needsWindow: Bool { source == .youtube && playing }
    private(set) var source: Source
    var asking = false                       // the page of what can play is up: only when somebody opens it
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
        var stays: Double = 6
        init(text: String, label: String = String(localized: "撤销"), stays: Double = 6, undo: (() -> Void)?) { self.text = text; self.label = label; self.undo = undo; self.stays = undo == nil ? 3 : stays }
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
    @ObservationIgnored private var cut: (v: String, when: Date)?        // YouTube was sounding when the app went away
    private(set) var started = false                                     // the engine holds the current song
    /// The page whose list is on. Its button stops and goes on; the button of any other page plays that page.
    private(set) var home = ""
    private(set) var reached: Reached? = .kept { didSet { Reached.kept = reached } }
    @ObservationIgnored private var end: String?                         // the last song of the list that was pressed: what comes after it is found for them
    @ObservationIgnored private var laid = false                         // nobody chose what waits: it is the day's list
    @ObservationIgnored private var day = ""                             // the day the waiting list belongs to
    @ObservationIgnored private var heardLast = Date.distantPast         // when something sounded last
    @ObservationIgnored private var lost: (v: String, when: Date)?       // the network went away under this song
    private(set) var seated = false                                      // YouTube's page has its place on the screen, seen or not

    var youtube: YouTube { engine(.youtube) as! YouTube }

    /// Tests give it other engines, another clock, and read its log.
    @ObservationIgnored var wall: () -> Date = { .now }
    @ObservationIgnored var offline: () -> Bool = { !Wire.shared.on }
    @ObservationIgnored var record: ([String: (any Sendable)?]) -> Void = { body in Task { let _: Nothing? = try? await Server.shared.post("api/play", body) } }

    init(_ given: [Source: any Engine] = [:], _ first: Source = .kept) {
        source = first
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(); self?.back(); self?.offer() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.leaving() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keep() }
        }
        for (s, e) in given { fit(e, s) }
        if given.isEmpty { Wire.shared.back = { [weak self] in self?.online() } }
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
        notice = Notice(text: String(localized: "锁屏接着听要 Premium"), label: String(localized: "去 YouTube Music")) { [weak self] in self?.handOver() }
    }

    /// Over to YouTube Music, from this song on and from where it is: that app goes on with the screen locked, for those who
    /// pay YouTube for it.
    func handOver() {
        guard let s = current, !handing else { return }
        let list = [s] + upcoming.prefix(49), at = elapsed, day = shelf.playlist.flatMap { shelf.today.contains(s) && queue.starts(with: shelf.today) ? $0 : nil }
        if playing { toggle() }
        Handed(songs: list.map { var s = $0; s.z = nil; return s }, at: at, when: wall(), home: home).write()
        handing = true
        Task {
            let u = await Handing.link(list, at: at, daily: day)
            handing = false
            await UIApplication.shared.open(u)
        }
    }

    /// Back from YouTube Music. How far the list has got there can only be reckoned from the clock, so it is offered, not done.
    func offer() {
        guard !playing, let h = Handed.read() else { return }
        Handed.forget()
        guard let i = h.now(wall()) else { return }
        notice = Notice(text: String(localized: "YouTube Music 大概放到《\(h.songs[i].name)》"), label: String(localized: "从这首接着"), stays: 14) { [weak self] in
            guard let self else { return }
            finish("stop"); list += 1
            queue = h.songs; index = i; home = h.home; end = nil; fails = 0
            load(play: source != .music, src: "resume")
        }
    }

    /// Another way to play, from the same place in the same song. Choosing the other app opens nothing: a press on play does.
    func use(_ s: Source) {
        guard s != source else { return }
        let was = playing, at = elapsed, held = started
        if held { finish("stop"); now.stop() }
        set(playing: false)
        source = s; Source.kept = s
        guard current != nil else { return }
        if held { load(play: was && s != .music, src: "resume", at: at) } else { warm() }
    }
    /// Back from the other app's way to this one's, with this song.
    func here() {
        use(.youtube)
        if !playing { toggle() }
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

    func play(_ list: [Song], at i: Int = 0, src: String = "pick", home h: String = "") {
        guard list.indices.contains(i) else { return }
        let s = list[i], same = s == current && started
        if same, h == home { return toggle() }
        if !same { finish("stop") }
        self.list += 1
        queue = list.filter { $0 == s || !shelf.isHidden($0) }
        index = queue.firstIndex(of: s) ?? 0
        home = h; end = list.count > 1 ? queue.last?.v : nil; day = shelf.date
        fails = 0
        // the song that is on, pressed in another list: it plays on, and that list comes after it
        if same { reach(s); now.follow(Array(upcoming)); return playing ? () : toggle() }
        load(play: true, src: src)
    }
    /// One song that was looked for: it, and then what goes with it, not whatever else the search found.
    func play(alone s: Song) {
        if s == current, started { return toggle() }
        play([s], src: "find", home: "find")
        guard s.lanes.isEmpty else { return }      // one of theirs: their own songs beside it follow already
        Task {
            nonisolated struct Near: Decodable, Sendable { let songs: [Song] }
            let got: Near? = try? await Server.shared.get("api/near", ["vid": s.v])
            guard let got, current == s, home == "find" else { return }
            let near = shelf.meet(got.songs).filter { $0 != s && !shelf.isHidden($0) }
            guard !near.isEmpty else { return }
            queue = Array(queue.prefix(index + 1)) + near
            if started { now.follow(Array(upcoming)) }
        }
    }
    /// Where a page's own button starts: today's list goes on from the song it had got to.
    func place(in songs: [Song], of h: String) -> Int {
        guard let r = reached, r.home == h, let i = songs.firstIndex(where: { $0.v == r.v }), i + 1 < songs.count else { return 0 }
        return i
    }
    private func reach(_ s: Song) { if home.hasPrefix("today:") { reached = Reached(home: home, v: s.v) } }

    /// Something to press when the app opens: the song they left, or today's list. Until something is pressed the list
    /// follows the day. A new day's list takes the place of whatever was left the day before, unless that is sounding or only
    /// just stopped.
    func ready(_ list: [Song], day d: String = "") {
        let idle = !playing && wall().timeIntervalSince(heardLast) > 1800
        if queue.isEmpty, let k = Kept.read(now: wall()), k.day == nil || k.day == d || wall().timeIntervalSince(k.when) < 1800 {
            self.list += 1; queue = k.songs.map { shelf.songs[$0.v] ?? $0 }; index = k.index; from = k.at < 15 ? 0 : k.at; home = k.home ?? ""; day = k.day ?? d; heardLast = k.when; laid = false
        } else if !d.isEmpty, d != day, idle, !list.isEmpty {
            if started { now.stop(); started = false }
            set(playing: false)
            self.list += 1; queue = list; index = 0; from = 0; home = "today:" + d; day = d; end = list.last?.v; laid = true
        } else {
            guard !started, from == 0, !list.isEmpty, queue != list, laid || queue.isEmpty else { return }
            self.list += 1; queue = list; index = 0; home = d.isEmpty ? "" : "today:" + d; day = d; end = list.last?.v; laid = true
        }
        elapsed = from; length = current?.d ?? 0
        Task { await fetchWords() }
        offer()
    }
    /// YouTube's page takes a while to come the first time. It is fetched before anything is pressed, so a press is answered at once.
    func warm() {
        guard source == .youtube, !started, let s = current else { return }
        seated = true
        youtube.warm(s, at: from)
    }
    /// Today's list from where it had got to, whatever was on.
    func playToday(_ list: [Song]) {
        let h = "today:" + shelf.date
        guard !list.isEmpty else { return }
        if started, home == h, current.map(list.contains) == true { return playing ? () : toggle() }
        play(list, at: place(in: list, of: h), src: "station", home: h)
    }
    /// Somebody else may hold this phone next.
    func clear() {
        finish("stop")
        if started { now.stop() }
        set(playing: false)
        queue = []; index = 0; started = false; from = 0; cut = nil; loop = false; elapsed = 0; length = 0; words = nil; wordsFor = ""; isOpen = false; notice = nil
        home = ""; day = ""; end = nil; reached = nil; lost = nil; heardLast = .distantPast
        Kept.forget(); Handed.forget()
    }
    private func keep() {
        guard started, queue.indices.contains(index) else { return }
        kept = .now
        Kept(queue, index, elapsed, when: wall(), day: day, home: home).write()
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
        if end == c.v { end = s.v }
        now.follow(Array(upcoming))
        say(String(localized: "下一首放《\(s.name)》"))
    }
    /// What comes next in another order, each song still near the one before it.
    func shuffle() {
        let rest = Array(upcoming), was = queue, c = current
        guard rest.count > 1 else { return }
        queue = Array(queue.prefix(index + 1)) + Mix.ordered(rest, first: c, limit: 999).filter { $0 != c }; end = nil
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
        say(theirs ? String(localized: "《\(s.name)》三个月不放") : String(localized: "《\(s.name)》不再推荐")) { [weak self] in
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
        say(theirs ? String(localized: "《\(s.name)》三个月不放") : String(localized: "《\(s.name)》不再推荐")) { [weak self] in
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
        over()
        index += n
        load(play: play && source != .music, src: src)       // going along the list doesn't call the other app each time
    }
    /// The list they pressed is through, and the music goes on with songs of theirs: said once.
    private func over() {
        guard let end, current?.v == end else { return }
        self.end = nil
        say(String(localized: "这张放完了，接着放你喜欢的"))
    }
    private func extend() {
        guard let last = current else { return }
        queue += Mix.onward(last, shelf.mine.filter { !shelf.isHidden($0) }, used: Set(queue.map(\.v)))
    }
    private var heardAt: Double { min(30, (length > 0 ? length : 60) / 2) }

    private func load(play: Bool, src: String, at: Double = 0) {
        guard let s = current else { return }
        lost = nil; laid = false; reach(s)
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
            over()
            index = i; elapsed = now.time; length = queue[i].d; seen = (elapsed, wall()); reach(queue[i])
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
            if offline() { return cutOff(s) }
            // this is when another way to play is worth offering
            return notice = Notice(text: code == -2 ? String(localized: "没有连上 Apple Music，稍后再试") : code == -1 ? String(localized: "没有连上 YouTube")
                                   : String(localized: "YouTube 现在不给你的网络放歌"), label: String(localized: "换一种放")) { [weak self] in self?.asking = true }
        }
        say(String(localized: "《\(s.name)》在你那里放不了，换下一首"))
        Task { try? await Task.sleep(for: .milliseconds(900)); if current == s, started { pass(5) } }
    }

    /// Nothing comes because there is no network: said as it is, and the song goes on when there is one again.
    private func cutOff(_ s: Song) {
        if lost?.v != s.v { lost = (s.v, wall()) }
        if notice?.text != String(localized: "没有网络，连上就接着放") { say(String(localized: "没有网络，连上就接着放")) }
    }
    func online() {
        if missed { Task { await fetchWords() } }
        guard let l = lost else { return }
        lost = nil
        guard current?.v == l.v, wall().timeIntervalSince(l.when) < 180 else { return }
        if !playing { toggle() } else if waits { now.start(current!, at: elapsed, next: Array(upcoming), play: true) }
    }

    // MARK: the clock and the listening log (the server learns from how a song ended)

    private func set(playing on: Bool) {
        if playing, !on { heardLast = wall() }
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
            else if !waits, wall().timeIntervalSince(moved.when) > 0.9 { waits = true; waking = true; if offline(), let s = current { cutOff(s) } }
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
        guard let s = current, wordsFor != s.v || missed else { return }
        words = nil; wordsFor = s.v; missed = false
        let q = ["vid": s.v, "t": s.t, "a": s.a.map(\.name).joined(separator: "|"), "al": s.al?.name ?? "", "d": String(Int(s.d))]
        let w: Words? = try? await Server.shared.get("api/lyrics", q)
        guard wordsFor == s.v else { return }
        words = w; missed = w == nil
    }
    /// The line being sung.
    var line: Int? {
        guard let w = words, w.timed, let ls = w.lines else { return nil }
        return ls.lastIndex { $0.t <= elapsed + 0.25 }
    }
}

/// Whether there is a network at all.
final class Wire {
    static let shared = Wire()
    private let monitor = NWPathMonitor()
    private(set) var on = true
    var back: (() -> Void)?
    private init() {
        monitor.pathUpdateHandler = { p in
            let on = p.status == .satisfied
            Task { @MainActor in
                let was = Wire.shared.on
                Wire.shared.on = on
                if on, !was { try? await Task.sleep(for: .milliseconds(600)); if Wire.shared.on { Wire.shared.back?() } }
            }
        }
        monitor.start(queue: .global(qos: .utility))
    }
}

/// How far today's list has got, for its button to go on from there.
nonisolated struct Reached: Codable, Equatable, Sendable {
    let home: String, v: String
    static var kept: Reached? {
        get { UserDefaults.standard.data(forKey: "reached").flatMap { try? JSONDecoder().decode(Reached.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "reached") }
    }
}

/// A list that went to YouTube Music, and when.
nonisolated struct Handed: Codable, Sendable {
    let songs: [Song], at: Double, when: Date, home: String
    /// The song that would be on by now, if it played on from there. Nothing for somebody who came straight back, who is still
    /// at the first song, or who has been away longer than the list is.
    func now(_ t: Date) -> Int? {
        var left = t.timeIntervalSince(when) + at
        guard left - at > 90 else { return nil }
        for (i, s) in songs.enumerated() {
            let d = s.d > 0 ? s.d : 230
            if left < d { return i > 0 ? i : nil }
            left -= d
        }
        return nil
    }
    func write() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: "handed") }
    static func read() -> Handed? { UserDefaults.standard.data(forKey: "handed").flatMap { try? JSONDecoder().decode(Handed.self, from: $0) } }
    static func forget() { UserDefaults.standard.removeObject(forKey: "handed") }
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
    let songs: [Song], index: Int, at: Double, when: Date, day: String?, home: String?

    init(_ queue: [Song], _ index: Int, _ at: Double, when: Date = .now, day: String? = nil, home: String? = nil) {
        self.day = day; self.home = home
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
