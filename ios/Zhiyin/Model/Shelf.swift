import Foundation
import Observation

/// The listener's whole library, on the phone. It opens from the last copy on disk at once and is read again behind it;
/// what they do here shows at once and is sent after.
@Observable
final class Shelf {
    static let shared = Shelf()

    private(set) var songs: [String: Song] = [:]
    private(set) var mine: [Song] = []          // newest like first, one per song
    private(set) var lanes: [Lane] = []
    private(set) var today: [Song] = []
    private(set) var kinds: [String: String] = [:]   // in today's list: new, again, mine
    private(set) var date = ""
    private(set) var playlist: String?
    private(set) var stage = Stage.empty
    private(set) var laneCount: [String: Int] = [:]
    private(set) var version = 0                // moves whenever what the pages show may have changed

    enum Stage: Equatable { case empty, loading, ready, signedOut, failed }

    private var likes: [String: Bool] = [:]     // what they changed here, over what the server said
    private(set) var hidden: Set<String> = []
    private var byKey: [String: Song] = [:]
    private var fetched = Date.distantPast
    private let file = URL.applicationSupportDirectory.appending(path: "home.json")

    // MARK: reading

    func open() async {
        guard Server.shared.pass != nil else { stage = .signedOut; return }
        if stage == .empty || stage == .signedOut {
            stage = .loading
            let file = file
            if let h = await Task.detached(operation: { () -> Home? in
                guard let d = try? Data(contentsOf: file) else { return nil }
                return try? JSONDecoder().decode(Home.self, from: d)
            }).value { take(h); stage = .ready }
        }
        await refresh()
    }

    func refresh(force: Bool = false) async {
        let stale = Date.now.timeIntervalSince(fetched) > 900 || date != Day.string(.now)
        guard force || stale else { return }
        do {
            let d = try await Server.shared.data(URLRequest(url: Server.shared.origin.appending(path: "api/home")))
            let h = try await Task.detached { try JSONDecoder().decode(Home.self, from: d) }.value
            fetched = .now
            likes = likes.filter { waiting[$0.key] != nil }
            take(h)
            stage = .ready
            let file = file
            Task.detached {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? d.write(to: file, options: .atomic)
            }
        } catch Trouble.signedOut {
            forget()
        } catch is CancellationError {
        } catch {
            if stage != .ready { stage = .failed }
        }
        await send()
    }

    private func take(_ h: Home) {
        var by: [String: Song] = [:], keys: [String: Song] = [:], own: [Song] = [], count: [String: Int] = [:]
        for s in h.songs {
            by[s.v] = s
            guard s.k == "mine" || s.k == "like" else { continue }
            if keys[s.key] != nil { continue }
            keys[s.key] = s
            own.append(s)
            for l in s.lanes { count[l, default: 0] += 1 }
        }
        songs = by.merging(songs.filter { by[$0.key] == nil }) { a, _ in a }   // songs met in the catalogue stay known
        byKey = keys
        mine = own.sorted { ($0.at ?? "") > ($1.at ?? "") }
        lanes = h.lanes
        laneCount = count
        kinds = Dictionary(h.today.map { ($0.v, $0.kind) }) { a, _ in a }
        today = h.today.compactMap { by[$0.v] }
        date = h.date
        playlist = h.pid
        hidden = Set(h.no).union(hidden)
        for (v, on) in likes { place(v, on) }
        version += 1
    }

    func forget() {
        Server.shared.signOut()
        Player.shared.clear()
        try? FileManager.default.removeItem(at: file)
        songs = [:]; mine = []; today = []; lanes = []; likes = [:]; hidden = []; byKey = [:]; waiting = [:]; fetched = .distantPast
        saveWaiting()
        stage = .signedOut
    }

    /// Songs from the catalogue: theirs if they already like it, under whatever video.
    func meet(_ found: [Song]) -> [Song] {
        found.map { s in
            if let have = songs[s.v] ?? byKey[s.key] { return have }
            songs[s.v] = s
            return s
        }
    }

    // MARK: what they say

    func isLiked(_ s: Song) -> Bool { likes[s.v] ?? (s.k == "mine" || s.k == "like") }
    func isHidden(_ s: Song) -> Bool { hidden.contains(s.v) }

    func like(_ s: Song, _ on: Bool) {
        likes[s.v] = on
        place(s.v, on)
        version += 1
        if s.k == "mine" {
            tell("api/unlike", ["vid": s.v, "back": on], as: "like:" + s.v)
        } else {
            tell("api/feedback", word(s, on ? "like" : "undo"), as: "like:" + s.v)
        }
    }

    /// Not this song again: a new one is never recommended, one of their own rests for a season.
    func hide(_ s: Song, _ on: Bool) {
        if on { hidden.insert(s.v) } else { hidden.remove(s.v) }
        version += 1
        if isLiked(s) {
            tell("api/mine/hush", ["vid": s.v, "days": on ? 90 : 0], as: "hide:" + s.v)
        } else {
            tell("api/feedback", word(s, on ? "dislike" : "undo"), as: "hide:" + s.v)
        }
    }

    private func word(_ s: Song, _ action: String) -> [String: any Sendable] {
        var w: [String: any Sendable] = ["vid": s.v, "action": action, "title": s.t, "artist": s.artist]
        if let l = s.lanes.first { w["lane"] = l }
        if let a = s.a.first?.id { w["artist_id"] = a }
        return w
    }

    private func place(_ v: String, _ on: Bool) {
        mine.removeAll { $0.v == v }
        guard on, var s = songs[v] else { return }
        if s.at == nil { s.at = Day.string(.now); songs[v] = s }
        let at = mine.firstIndex { ($0.at ?? "") <= (s.at ?? "") } ?? mine.endIndex
        mine.insert(s, at: at)
        byKey[s.key] = s
    }

    // MARK: sending, kept until it arrives

    private struct Note: Codable { let path: String, body: Data, at: Date }
    private var waiting: [String: Note] = {
        guard let d = UserDefaults.standard.data(forKey: "waiting") else { return [:] }
        return (try? JSONDecoder().decode([String: Note].self, from: d)) ?? [:]
    }()
    private var sending = false
    private func saveWaiting() { UserDefaults.standard.set(try? JSONEncoder().encode(waiting), forKey: "waiting") }

    private func tell(_ path: String, _ body: [String: any Sendable], as name: String) {
        guard let d = try? JSONSerialization.data(withJSONObject: body) else { return }
        waiting[name] = Note(path: path, body: d, at: .now)
        saveWaiting()
        Task { await send() }
    }

    private func send() async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        for (name, note) in waiting.sorted(by: { $0.value.at < $1.value.at }) {
            var r = URLRequest(url: Server.shared.origin.appending(path: note.path))
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = note.body
            do { _ = try await Server.shared.data(r) } catch Trouble.offline { return } catch Trouble.signedOut { return } catch {}
            if waiting[name]?.at == note.at { waiting[name] = nil }
        }
        saveWaiting()
    }

    // MARK: finding

    /// Their own songs first, the ones they play most on top.
    func own(matching q: String) -> [Song] {
        let f = fold(q)
        guard !f.isEmpty else { return [] }
        return mine.filter { s in s.s.split(separator: "|").contains { $0.contains(f) } }
            .sorted { a, b in
                let x = a.s.hasPrefix(f), y = b.s.hasPrefix(f)
                return x != y ? x : a.plays > b.plays
            }
    }
    func own(by id: String, _ name: String) -> [Song] {
        mine.filter { $0.a.contains { $0.id == id || $0.name == name } }.sorted { ($0.plays, $0.at ?? "") > ($1.plays, $1.at ?? "") }
    }
    func own(in lane: String) -> [Song] { mine.filter { $0.lanes.contains(lane) } }
    func fresh(in lane: String? = nil) -> [Song] {
        songs.values.filter { $0.k == "new" && !isHidden($0) && !isLiked($0) && $0.plays == 0 && (lane == nil || $0.lanes.contains(lane!)) }
            .sorted { ($0.f ?? 0, $0.v) > ($1.f ?? 0, $1.v) }
    }
}
