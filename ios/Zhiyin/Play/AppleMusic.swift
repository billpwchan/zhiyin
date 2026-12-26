import AVFoundation
import MediaPlayer
import StoreKit

/// What the engine needs of the system's own player, which holds a queue and goes on with it while this app sleeps.
protocol Deck: AnyObject {
    var changed: (() -> Void)? { get set }
    var on: Bool { get }                        // something sounds
    var at: Double { get set }
    var song: (id: String, index: Int?, length: Double)? { get }
    func load(_ id: String) async throws        // a queue of this one song, ready to play
    /// What stands after a place in the queue is replaced; says what the queue is then.
    func follow(_ i: Int, with ids: [String]) async throws -> [String]
    func play()
    func pause()
    func stop()
    func loop(_ on: Bool)
}
extension Deck { func loop(_ on: Bool) {} }

/// The Music app's own player, for a phone where the one above stops when the app is left (Apple's page says it does, most
/// phones go on). It can't be read or edited: a list that only grows is added to, any other change sets it anew.
final class MusicAppDeck: Deck {
    var changed: (() -> Void)?
    private let player = MPMusicPlayerController.systemMusicPlayer
    private var watching: [NSObjectProtocol] = []
    private var held: [String] = [], gone = 0       // what it was given, and how many of ours came before that

    init() {
        player.beginGeneratingPlaybackNotifications()
        watching = [.MPMusicPlayerControllerPlaybackStateDidChange, .MPMusicPlayerControllerNowPlayingItemDidChange].map {
            NotificationCenter.default.addObserver(forName: $0, object: player, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.changed?() } }
        }
    }
    var on: Bool { [.playing, .seekingForward, .seekingBackward].contains(player.playbackState) }
    var at: Double {
        get { let t = player.currentPlaybackTime; return t.isFinite ? max(0, t) : 0 }
        set { player.currentPlaybackTime = newValue }
    }
    var song: (id: String, index: Int?, length: Double)? {
        guard let x = player.nowPlayingItem else { return nil }
        let i = held.firstIndex(of: x.playbackStoreID) ?? (player.indexOfNowPlayingItem == NSNotFound ? nil : player.indexOfNowPlayingItem)
        return (x.playbackStoreID, i.map { $0 + gone }, x.playbackDuration)
    }
    func load(_ id: String) async throws {
        held = [id]; gone = 0
        player.setQueue(with: MPMusicPlayerStoreQueueDescriptor(storeIDs: held))
        try await player.prepareToPlay()
        player.shuffleMode = .off; player.repeatMode = .none
    }
    func follow(_ i: Int, with ids: [String]) async throws -> [String] {
        let k = min(max(0, i - gone), max(0, held.count - 1)), tail = Array(held.dropFirst(k + 1)), before = [String](repeating: "", count: gone)
        if ids.starts(with: tail) {
            let more = Array(ids.dropFirst(tail.count))
            if !more.isEmpty { player.append(MPMusicPlayerStoreQueueDescriptor(storeIDs: more)); held += more }
            return before + held
        }
        guard held.indices.contains(k) else { return before + held }
        let was = on, t = at, q = MPMusicPlayerStoreQueueDescriptor(storeIDs: [held[k]] + ids), head = Array(held.prefix(k))
        q.setStartTime(t, forItemWithStoreID: held[k])
        player.setQueue(with: q)
        try await player.prepareToPlay()
        if was { player.play() }
        gone += k; held = [held[k]] + ids
        return before + head + held
    }
    func play() { player.play() }
    func pause() { player.pause() }
    func stop() { player.stop() }
    func loop(_ on: Bool) { player.repeatMode = on ? .one : .none }
}

final class SystemDeck: Deck {
    var changed: (() -> Void)?
    private let player = MPMusicPlayerController.applicationQueuePlayer
    private var watching: [NSObjectProtocol] = []

    init() {
        player.beginGeneratingPlaybackNotifications()
        watching = [.MPMusicPlayerControllerPlaybackStateDidChange, .MPMusicPlayerControllerNowPlayingItemDidChange].map {
            NotificationCenter.default.addObserver(forName: $0, object: player, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.changed?() } }
        }
    }
    var on: Bool { [.playing, .seekingForward, .seekingBackward].contains(player.playbackState) }
    var at: Double {
        get { let t = player.currentPlaybackTime; return t.isFinite ? max(0, t) : 0 }
        set { player.currentPlaybackTime = newValue }
    }
    var song: (id: String, index: Int?, length: Double)? {
        guard let x = player.nowPlayingItem else { return nil }
        let i = player.indexOfNowPlayingItem
        return (x.playbackStoreID, i == NSNotFound ? nil : i, x.playbackDuration)
    }
    func load(_ id: String) async throws {
        player.setQueue(with: MPMusicPlayerStoreQueueDescriptor(storeIDs: [id]))
        try await player.prepareToPlay()
        player.repeatMode = .none; player.shuffleMode = .off        // said before, some phones refuse to prepare at all
    }
    func follow(_ i: Int, with ids: [String]) async throws -> [String] {
        let q = try await player.perform(queueTransaction: { @Sendable q in   // the system runs this on a queue of its own
            let items = q.items
            for x in items.dropFirst(i + 1) { q.remove(x) }
            if !ids.isEmpty { q.insert(MPMusicPlayerStoreQueueDescriptor(storeIDs: ids), after: items.indices.contains(i) ? items[i] : items.last) }
        })
        return q.items.map(\.playbackStoreID)
    }
    func play() { player.play() }
    func pause() { player.pause() }
    func stop() { player.stop() }
    func loop(_ on: Bool) { player.repeatMode = on ? .one : .none }
}

/// Whole songs from the listener's own Apple Music, with the screen off and on the lock screen. The next songs are handed
/// to the system well ahead, because it goes on with them while this app sleeps.
final class AppleMusic: Engine {
    struct Slot: Equatable { let id: String, v: String; var d = 0.0 }        // Apple's song, ours, and its length

    var tell: ((Event) -> Void)?
    private var deck: any Deck
    private let spare: () -> any Deck
    private var left: (when: Date, place: Double)?      // it was sounding when the app was left
    private var again = false                   // the same song again and again
    private var song: Song?
    private let find: (Song, _ first: Bool) async -> Catalog.Answer
    private let door: () async -> Door
    private var order: [Slot] = []              // the system's queue, as far as we know
    private var here = 0                        // the one sounding, in that order
    private var ahead: [Song] = []              // what should come after it
    private var target: [Slot] = []             // the same, as far as Apple's names for them are known
    private var taken: [Slot]?                  // the last list the system took
    private var handing = false
    private var turn = 0                        // counts starts: what was asked for an earlier song no longer matters
    private var lining = 0                      // counts look-ups of what comes next, for the same reason
    private var ready = false                   // the system holds the song that was asked for
    private var wanted = false                  // it should be sounding
    private var sounded = false                 // it has sounded
    private var said: Bool?                     // what was told last: sounding or not
    private var place = 0.0                     // where the song was when we last looked
    private var looked = Date.now               // and when that was
    var wall: () -> Date = { .now }
    static let deep = 30                        // about two hours
    var patience = 25.0                         // seconds from a press to the first sound

    var time: Double { ready ? deck.at : place }
    var length: Double { ready ? deck.song?.length ?? 0 : 0 }

    /// The two questions it asks the world can be answered by a test instead.
    init(deck: (any Deck)? = nil, spare: (() -> any Deck)? = nil, find: ((Song, Bool) async -> Catalog.Answer)? = nil, door: (() async -> Door)? = nil) {
        let deck = deck ?? (UserDefaults.standard.bool(forKey: "deck.outside") ? MusicAppDeck() : SystemDeck())
        self.deck = deck
        self.spare = spare ?? { MusicAppDeck() }
        self.find = find ?? { await Catalog.shared.find($0, first: $1) }
        self.door = door ?? { await AppleMusic.door() }
        deck.changed = { [weak self] in self?.look() }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.away() } }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.home() } }
    }

    // MARK: with the app out of sight

    func away() { left = ready && deck.on ? (wall(), deck.at) : nil }
    /// The song stood still from the moment the app was left: on this phone that player doesn't go on. The Music app's does,
    /// from now on, and the song goes on at once.
    func home() {
        guard let l = left, let s = song, !(deck is MusicAppDeck), ready, !deck.on, wall().timeIntervalSince(l.when) > 8, abs(deck.at - l.place) < 4,
              deck.song?.index == nil || deck.song?.index == here else { left = nil; return }
        left = nil
        deck.changed = nil; deck.stop()
        deck = spare()
        deck.changed = { [weak self] in self?.look() }
        UserDefaults.standard.set(true, forKey: "deck.outside")
        start(s, at: l.place, next: ahead, play: true)
    }
    func loop(_ on: Bool) { again = on; if ready { deck.loop(on) } }

    func start(_ s: Song, at: Double, next: [Song], play: Bool) {
        turn += 1
        let n = turn
        ready = false; wanted = play; sounded = false; said = nil; place = at
        ahead = next; order = []; here = 0; target = []; taken = nil; song = s
        if deck.on { deck.pause() }             // the last song doesn't play on while this one is looked up
        if play { watch() }
        Task {
            let hold = Hold(); defer { hold.end() }
            let id: String
            switch await find(s, true) {
            case .is(let x): id = x
            case .none: if n == turn { tell?(.missing) }; return
            case .unknown: if n == turn { tell?(.failed(-2)) }; return
            }
            guard n == turn else { return }
            do { try await deck.load(id) } catch {
                let why = n == turn ? await reason(error) : .missing
                if n == turn { tell?(why) }
                return
            }
            guard n == turn else { return }
            order = [Slot(id: id, v: s.v, d: s.d)]; looked = wall()
            if place > 1 { deck.at = place }
            if again { deck.loop(true) }
            ready = true
            if wanted { deck.play() }
            await line()
        }
    }

    private func reason(_ e: Error) async -> Event {
        switch (e as? MPError)?.code {
        case .notFound, .notSupported: return .missing
        case .networkConnectionFailed, .requestTimedOut, .cancelled: return .failed(-2)
        case .permissionDenied, .cloudServiceCapabilityMissing: return .failed(-3)
        default: break
        }
        switch await door() { case .open: return .missing; case .unknown: return .failed(-2); default: return .failed(-3) }
    }
    /// A press that never comes to sound is said to have failed.
    private func watch() {
        let n = turn, limit = patience
        Task {
            try? await Task.sleep(for: .seconds(limit))
            guard n == turn else { return }
            look()
            guard n == turn, wanted, !sounded else { return }
            stop()
            tell?(.failed(-2))
        }
    }

    // MARK: what comes next

    func follow(_ next: [Song]) {
        ahead = next
        if ready { Task { let hold = Hold(); defer { hold.end() }; await line() } }
    }

    /// Hands over what comes after the current song: at once the songs whose names at Apple are known, then the others in
    /// their places as they are found.
    private func line() async {
        lining += 1
        let n = lining, t = turn, list = Array(ahead.prefix(Self.deep))
        var got: [String: String] = [:], silent = 0
        func slots() -> [Slot] {
            var out: [Slot] = []
            for s in list { if let id = got[s.v], id != (order.indices.contains(here) ? order[here].id : ""), !out.contains(where: { $0.id == id }) { out.append(Slot(id: id, v: s.v, d: s.d)) } }
            return out
        }
        for s in list { if let id = s.am { got[s.v] = id } else if case .is(let id)? = await Catalog.shared.known(s.v) { got[s.v] = id } }
        guard n == lining, t == turn else { return }
        await hand(slots())
        var last = Date.distantPast
        for s in list where got[s.v] == nil {
            guard n == lining, t == turn, silent < 2 else { return }
            let a = await find(s, false)
            guard n == lining, t == turn else { return }
            if a == .unknown { silent += 1 } else { silent = 0 }
            guard case .is(let id) = a else { continue }
            got[s.v] = id
            if Date.now.timeIntervalSince(last) > 8 { await hand(slots()); last = .now }
        }
        guard n == lining, t == turn else { return }
        await hand(slots())
    }

    /// One change of the system's queue at a time; a newer wish waits for the one under way and then replaces it.
    private func hand(_ want: [Slot]) async {
        target = want
        guard !handing else { return }
        handing = true; defer { handing = false }
        var tries = 0
        while ready, target != taken, target != Array(order.dropFirst(here + 1)) {
            let t = turn, want = target, keep = deck.song?.index ?? here
            if let l = deck.song?.length, l > 0, deck.on, l - deck.at < 2 { try? await Task.sleep(for: .seconds(2.5)); continue }   // not across a change of song
            do {
                let now = try await deck.follow(keep, with: want.map(\.id))
                guard t == turn else { continue }
                order = settle(now, keep, want); taken = want; tries = 0
                look()
            } catch {
                guard t == turn else { continue }
                tries += 1
                if tries > 4 { return }
                try? await Task.sleep(for: .seconds(Double(tries)))
            }
        }
    }
    /// Apple may have left songs out, or put its own copy in a song's place under another id.
    private func settle(_ now: [String], _ keep: Int, _ want: [Slot]) -> [Slot] {
        let head = Array(order.prefix(keep + 1))
        guard now.count > keep else { return head + want }
        var out = head, left = want[...]
        for (k, id) in now.enumerated() where k >= head.count {
            if let j = left.firstIndex(where: { $0.id == id }) { out.append(left[j]); left = left[(j + 1)...] }
            else { out.append(now.count == head.count + want.count ? want[k - head.count] : Slot(id: id, v: "")) }
        }
        return out
    }

    // MARK: what the system did

    func play() { wanted = true; if ready { deck.play() }; if !sounded { watch() } }
    func pause() { wanted = false; if ready { deck.pause() } }
    func seek(_ t: Double) { place = t; if ready { deck.at = t } }
    func stop() { turn += 1; ready = false; wanted = false; deck.stop() }

    /// Catches up with the system: on to another song, to the end, playing or not. Asked after every notice from it, on
    /// every tick of the clock and when the app comes back, so nothing is read before it is true.
    func look() {
        guard ready else { return }
        let on = deck.on, song = deck.song
        if !on, said == true, over(song) {
            let past = order.dropFirst(here + 1).map(\.v)
            ready = false; said = nil; sounded = false
            tell?(.ended(past: past))
            return
        }
        if let song, let i = position(song), i != here {
            let past = i > here + 1 ? order[(here + 1) ..< i].map(\.v) : []
            here = i; place = deck.at
            self.song = ahead.first { $0.v == order[i].v } ?? self.song
            tell?(.moved(order[i].v, past: past))
            guard ready else { return }
        }
        if on { sounded = true; wanted = true; place = deck.at }
        looked = wall()
        guard on || sounded, on != said else { return }       // before the first sound, "not playing" is no news
        said = on
        tell?(on ? .playing : .paused)
    }
    /// At its end the system's queue goes back to its first song and waits there, or holds nothing at all.
    private func over(_ song: (id: String, index: Int?, length: Double)?) -> Bool {
        guard let song else { return true }
        guard let i = song.index else { return false }
        if i != here { return i < here }
        guard place > 2, deck.at < 0.5 else { return false }
        // back at the start of the song we knew: put there by hand, unless there was time for most of the queue
        let rest = order.dropFirst(here + 1).reduce(0) { $0 + ($1.d > 0 ? $1.d : 200) }
        return rest == 0 || wall().timeIntervalSince(looked) > 0.6 * rest
    }
    private func position(_ song: (id: String, index: Int?, length: Double)) -> Int? {
        if let i = song.index, order.indices.contains(i), order[i].id == song.id { return i }
        if let i = order.indices.dropFirst(here).first(where: { order[$0].id == song.id }) ?? order.firstIndex(where: { $0.id == song.id }) { return i }
        guard let i = song.index, !handing else { return nil }  // while a change is under way, wait for what it says
        return order.indices.contains(i) ? i : nil              // another copy: its place tells which it is
    }

    /// Keeps the app awake for what must be finished with the screen off.
    private final class Hold {
        private var id = UIBackgroundTaskIdentifier.invalid
        init() { id = UIApplication.shared.beginBackgroundTask { [weak self] in self?.end() } }
        func end() { if id != .invalid { UIApplication.shared.endBackgroundTask(id); id = .invalid } }
    }

    // MARK: may we

    enum Door: Equatable { case open, unasked, refused, noSubscription, unknown }

    static func door() async -> Door {
        switch MPMediaLibrary.authorizationStatus() {
        case .notDetermined: return .unasked
        case .authorized: break
        default: return .refused
        }
        guard let can = try? await SKCloudServiceController().requestCapabilities() else { return .unknown }    // nobody answered
        return can.contains(.musicCatalogPlayback) ? .open : .noSubscription
    }
    static func ask() async -> Door {
        _ = await MPMediaLibrary.requestAuthorization()
        return await door()
    }
}

/// Which song of Apple's catalogue ours is. The server has looked most of them up; the rest are asked from here, once.
actor Catalog {
    static let shared = Catalog()
    enum Answer: Equatable, Sendable { case `is`(String), none, unknown }   // unknown: nobody answered, ask again later
    private var known: [String: String] = UserDefaults.standard.dictionary(forKey: "apple") as? [String: String] ?? [:]
    private var next = Date.distantPast
    private var store: String?

    /// What was found before, without asking anybody.
    func known(_ v: String) -> Answer? { known[v].map { $0.isEmpty ? .none : .is($0) } }

    func find(_ s: Song, first: Bool = false) async -> Answer {
        if let id = s.am { return .is(id) }
        let v = s.v
        if let a = known(v) { return a }
        // Apple's search takes about twenty questions a minute; the song somebody pressed doesn't stand in line
        let at = first ? .now : max(next, .now)
        next = max(next, .now).addingTimeInterval(3.1)
        if at > .now { try? await Task.sleep(for: .seconds(at.timeIntervalSinceNow)) }
        if let a = known(v) { return a }
        guard let found = await ask(s) else { return .unknown }
        known[v] = found
        UserDefaults.standard.set(known, forKey: "apple")
        return found.isEmpty ? .none : .is(found)
    }

    /// The shop of their Apple account, which need not be where the phone thinks it is.
    private func country() async -> String {
        if let store { return store }
        let code = MPMediaLibrary.authorizationStatus() == .authorized ? try? await SKCloudServiceController().requestStorefrontCountryCode() : nil
        store = code
        return code ?? Locale.current.region?.identifier ?? "HK"
    }

    nonisolated(unsafe) private static let backing = /karaoke|カラオケ|オルゴール|오르골|반주|노래방|伴奏|instrumental|backing track|made famous|originally performed|in the style of/.ignoresCase()
    private struct Got: Decodable, Sendable {
        struct Item: Decodable, Sendable { let trackId: Int?, trackName: String?, artistName: String?, collectionName: String?, trackTimeMillis: Double?, isStreamable: Bool? }
        let results: [Item]
    }

    private func ask(_ s: Song) async -> String? {
        let (name, artist, length) = (s.name, s.artist, s.d)
        let country = await country()
        var u = URLComponents(string: "https://itunes.apple.com/search")!
        u.queryItems = [.init(name: "term", value: "\(artist) \(name)"), .init(name: "country", value: country), .init(name: "media", value: "music"),
                        .init(name: "entity", value: "song"), .init(name: "limit", value: "10")]
        guard let (d, r) = try? await URLSession.shared.data(from: u.url!), (r as? HTTPURLResponse)?.statusCode == 200,
              let got = try? JSONDecoder().decode(Got.self, from: d) else { return nil }
        let title = fold(name), by = fold(artist), backing = s.t.contains(Self.backing)
        for (i, x) in got.results.enumerated() where x.isStreamable != false {
            guard let id = x.trackId, let xn = x.trackName, let xa = x.artistName else { continue }
            if !backing, "\(xn) \(x.collectionName ?? "") \(xa)".contains(Self.backing) { continue }   // a tune to sing over
            let t = fold(xn), a = fold(xa), off = abs((x.trackTimeMillis ?? 0) / 1000 - length)
            let sameName = t == title || t.hasPrefix(title) || title.hasPrefix(t), sameArtist = a.contains(by) || by.contains(a)
            // stores file many Cantonese and Korean songs under an English title or name: same length, near the top
            if sameName && sameArtist && (length == 0 || off < 6) || i < 3 && off < 1.5 && length > 0 && (sameName || sameArtist) { return String(id) }
        }
        return ""
    }
}
