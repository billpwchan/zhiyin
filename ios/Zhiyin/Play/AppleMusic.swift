import AVFoundation
import MediaPlayer
import StoreKit

/// Whole songs from the listener's own Apple Music, with the screen off and on the lock screen. The system's player holds
/// the queue, so the next songs are handed to it ahead of time.
final class AppleMusic: Engine {
    var tell: ((Event) -> Void)?
    private let player = MPMusicPlayerController.applicationQueuePlayer
    private var ids: [String: String] = [:]     // Apple's id → our song
    private var given: [String] = []            // what the system's queue holds after the current one
    private var asked = 0
    private var watching: [NSObjectProtocol] = []

    var time: Double { let t = player.currentPlaybackTime; return t.isFinite ? max(0, t) : 0 }
    var length: Double { player.nowPlayingItem?.playbackDuration ?? 0 }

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
        asked += 1
        let n = asked
        given = []
        Task {
            guard let id = await Catalog.shared.find(s) else { if n == asked { tell?(.missing) }; return }
            guard n == asked else { return }
            ids[id] = s.v
            player.setQueue(with: MPMusicPlayerStoreQueueDescriptor(storeIDs: [id]))
            do {
                try await player.prepareToPlay()
                guard n == asked else { return }
                if at > 1 { player.currentPlaybackTime = at }
                if play { player.play() }
            } catch {
                if n == asked { tell?(.missing) }
                return
            }
            await line(next, n)
        }
    }

    func follow(_ next: [Song]) {
        guard asked > 0 else { return }
        let n = asked
        Task { await line(next, n) }
    }

    /// Rebuilds what comes after the current song, a few songs deep: enough for half an hour with the app asleep.
    private func line(_ next: [Song], _ n: Int) async {
        var want: [String] = []
        for s in next.prefix(10) {
            guard let id = await Catalog.shared.find(s) else { continue }
            guard n == asked else { return }
            ids[id] = s.v
            if id != player.nowPlayingItem?.playbackStoreID { want.append(id) }
        }
        guard n == asked, want != given else { return }
        given = want
        _ = try? await player.perform(queueTransaction: { q in
            let here = MPMusicPlayerController.applicationQueuePlayer.indexOfNowPlayingItem
            for item in q.items.dropFirst(here == NSNotFound ? 1 : here + 1) { q.remove(item) }
            q.insert(MPMusicPlayerStoreQueueDescriptor(storeIDs: want), after: q.items.last)
        })
    }

    func play() { player.play() }
    func pause() { player.pause() }
    func seek(_ t: Double) { player.currentPlaybackTime = t }
    func stop() { asked += 1; player.stop() }

    private func changed() {
        switch player.playbackState {
        case .playing: tell?(.playing)
        case .paused, .interrupted: tell?(.paused)
        case .stopped: if given.isEmpty, asked > 0, player.nowPlayingItem == nil { tell?(.ended) } else { tell?(.paused) }
        default: break
        }
    }
    private func moved() {
        guard let id = player.nowPlayingItem?.playbackStoreID, let v = ids[id] else { return }
        if let i = given.firstIndex(of: id) { given.removeFirst(i + 1) }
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
    private var known: [String: String] = UserDefaults.standard.dictionary(forKey: "apple") as? [String: String] ?? [:]
    private var last = Date.distantPast

    func find(_ s: Song) async -> String? {
        if let id = s.am { return id }
        let v = s.v
        if let id = known[v] { return id.isEmpty ? nil : id }
        // Apple's search takes about twenty questions a minute
        let wait = 1.2 - Date.now.timeIntervalSince(last)
        last = .now.addingTimeInterval(max(0, wait))
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        guard let found = await ask(s) else { return nil }   // no answer is not a no
        known[v] = found
        UserDefaults.standard.set(known, forKey: "apple")
        return found.isEmpty ? nil : found
    }

    private struct Answer: Decodable, Sendable {
        struct Item: Decodable, Sendable { let trackId: Int?, trackName: String?, artistName: String?, trackTimeMillis: Double?, isStreamable: Bool? }
        let results: [Item]
    }

    private func ask(_ s: Song) async -> String? {
        let (name, artist, length) = (s.name, s.artist, s.d)
        let country = Locale.current.region?.identifier ?? "HK"
        var u = URLComponents(string: "https://itunes.apple.com/search")!
        u.queryItems = [.init(name: "term", value: "\(artist) \(name)"), .init(name: "country", value: country), .init(name: "media", value: "music"),
                        .init(name: "entity", value: "song"), .init(name: "limit", value: "10")]
        guard let (d, r) = try? await URLSession.shared.data(from: u.url!), (r as? HTTPURLResponse)?.statusCode == 200,
              let got = try? JSONDecoder().decode(Answer.self, from: d) else { return nil }
        let title = fold(name), by = fold(artist)
        for (i, x) in got.results.enumerated() where x.isStreamable != false {
            guard let id = x.trackId, let xn = x.trackName, let xa = x.artistName else { continue }
            let t = fold(xn), a = fold(xa), off = abs((x.trackTimeMillis ?? 0) / 1000 - length)
            let sameName = t == title || t.hasPrefix(title) || title.hasPrefix(t), sameArtist = a.contains(by) || by.contains(a)
            // stores file many Cantonese and Korean songs under an English title or name: same length, near the top
            if sameName && sameArtist && (length == 0 || off < 6) || i < 3 && off < 1.5 && length > 0 && (sameName || sameArtist) { return String(id) }
        }
        return ""
    }
}
