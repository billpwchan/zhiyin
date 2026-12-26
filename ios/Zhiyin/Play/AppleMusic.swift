import AVFoundation
import MediaPlayer
import StoreKit

/// Whole songs from the listener's own Apple Music, with the screen off and on the lock screen. The system's player holds
/// the queue, and goes on with it while this app sleeps, so the next songs are handed to it well ahead.
final class AppleMusic: Engine {
    var tell: ((Event) -> Void)?
    private let player = MPMusicPlayerController.applicationQueuePlayer
    private var ids: [String: String] = [:]     // Apple's id → our song
    private var order: [String] = []            // the system's queue, as it was last handed over
    private var here = 0                        // the one sounding, in that order
    private var ahead: [Song] = []              // what should come after it
    private var turn = 0                        // counts starts: what was asked for an earlier song no longer matters
    private var lining = 0                      // counts hand-overs, for the same reason
    private var ready = false                   // the system holds the song that was asked for
    private var wanted = false                  // it should be sounding
    private var sounded = false                 // it has sounded
    private var place = 0.0
    private var watching: [NSObjectProtocol] = []
    static let deep = 30                        // about two hours

    var time: Double { let t = player.currentPlaybackTime; return ready && t.isFinite ? max(0, t) : place }
    var length: Double { ready ? player.nowPlayingItem?.playbackDuration ?? 0 : 0 }

    init() {
        player.beginGeneratingPlaybackNotifications()
        player.repeatMode = .none
        player.shuffleMode = .off
        let nc = NotificationCenter.default
        watching = [
            nc.addObserver(forName: .MPMusicPlayerControllerPlaybackStateDidChange, object: player, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.changed() } },
            nc.addObserver(forName: .MPMusicPlayerControllerNowPlayingItemDidChange, object: player, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.moved() } },
            nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.moved(); self?.changed() } },
        ]
    }

    func start(_ s: Song, at: Double, next: [Song], play: Bool) {
        turn += 1
        let n = turn
        ready = false; wanted = play; sounded = false; place = at
        ahead = next; order = []; here = 0
        if player.playbackState == .playing { player.pause() }      // the last song doesn't play on while this one is looked up
        Task {
            let id: String
            switch await Catalog.shared.find(s) {
            case .is(let x): id = x
            case .none: if n == turn { tell?(.missing) }; return
            case .unknown: if n == turn { tell?(.failed(-2)) }; return
            }
            guard n == turn else { return }
            ids[id] = s.v
            player.setQueue(with: MPMusicPlayerStoreQueueDescriptor(storeIDs: [id]))
            do { try await player.prepareToPlay() } catch {
                guard n == turn else { return }
                let open = await AppleMusic.door() == .open
                if n == turn { tell?(open ? .missing : .failed(-3)) }
                return
            }
            guard n == turn else { return }
            order = [id]
            if place > 1 { player.currentPlaybackTime = place }
            ready = true
            if wanted { player.play() }
            await line()
        }
    }

    func follow(_ next: [Song]) {
        ahead = next
        if ready { Task { await line() } }
    }

    /// Hands over what comes after the current song. Songs the server hasn't matched yet take a while to look up, so
    /// what is known goes first.
    private func line() async {
        lining += 1
        let n = lining, t = turn
        var want: [String] = [], last = Date.now
        for s in ahead.prefix(Self.deep) {
            guard case .is(let id) = await Catalog.shared.find(s) else { continue }
            guard n == lining, t == turn else { return }
            ids[id] = s.v
            if !want.contains(id), !order.indices.contains(here) || id != order[here] { want.append(id) }
            if Date.now.timeIntervalSince(last) > 1.5 { await hand(want, n, t); last = .now }
        }
        await hand(want, n, t)
    }
    private func hand(_ want: [String], _ n: Int, _ t: Int) async {
        guard n == lining, t == turn, want != Array(order.dropFirst(here + 1)) else { return }
        let i = player.indexOfNowPlayingItem, keep = i == NSNotFound ? here : i
        let done: Void? = try? await {
            _ = try await player.perform(queueTransaction: { @Sendable q in   // the system runs this on a queue of its own
                for item in q.items.dropFirst(keep + 1) { q.remove(item) }
                if !want.isEmpty { q.insert(MPMusicPlayerStoreQueueDescriptor(storeIDs: want), after: q.items.last) }
            })
        }()
        guard done != nil, t == turn else { return }                 // not taken: the next hand-over tries again
        order = Array(order.prefix(keep + 1)) + want
    }

    func play() { wanted = true; if ready { player.play() } }
    func pause() { wanted = false; if ready { player.pause() } }
    func seek(_ t: Double) { place = t; if ready { player.currentPlaybackTime = t } }
    func stop() { turn += 1; ready = false; wanted = false; player.stop() }

    private func changed() {
        guard ready else { return }
        switch player.playbackState {
        case .playing: wanted = true; sounded = true; tell?(.playing)
        case .paused, .interrupted: tell?(.paused)
        case .stopped: if sounded, player.nowPlayingItem == nil { sounded = false; tell?(.ended) } else { tell?(.paused) }
        default: break
        }
    }
    private func moved() {
        guard ready, let id = player.nowPlayingItem?.playbackStoreID else { return }
        let i = player.indexOfNowPlayingItem
        // Apple may put its own local copy in a song's place, under another id: then its position tells which it is
        guard let v = ids[id] ?? (order.indices.contains(i) ? ids[order[i]] : nil) else { return }
        if order.indices.contains(i), ids[order[i]] == v { here = i } else if let j = order.lastIndex(where: { ids[$0] == v }) { here = j }
        tell?(.moved(v))
    }

    // MARK: may we

    enum Door: Equatable { case open, unasked, refused, noSubscription }

    static func door() async -> Door {
        switch MPMediaLibrary.authorizationStatus() {
        case .notDetermined: return .unasked
        case .authorized: break
        default: return .refused
        }
        let can = (try? await SKCloudServiceController().requestCapabilities()) ?? []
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

    func find(_ s: Song) async -> Answer {
        if let id = s.am { return .is(id) }
        let v = s.v
        if let id = known[v] { return id.isEmpty ? .none : .is(id) }
        // Apple's search takes about twenty questions a minute
        let at = max(next, .now)
        next = at.addingTimeInterval(3.1)
        if at > .now { try? await Task.sleep(for: .seconds(at.timeIntervalSinceNow)) }
        if let id = known[v] { return id.isEmpty ? .none : .is(id) }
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
