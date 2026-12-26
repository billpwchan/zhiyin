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

    /// What they changed here, over what the server said. It holds until the server has been told and then asked: an answer
    /// from before that knows nothing of it. Kept on disk, because the copy of the library there may be older.
    private struct Word: Codable { let on: Bool; var sent: Date? }
    private var likes: [String: Word] = Shelf.saved("likes")
    private var hides: [String: Word] = Shelf.saved("hides")
    private static func saved<T: Decodable>(_ k: String) -> [String: T] {
        UserDefaults.standard.data(forKey: k).flatMap { try? JSONDecoder().decode([String: T].self, from: $0) } ?? [:]
    }
    private func save() {
        for (k, w) in ["likes": likes, "hides": hides] { UserDefaults.standard.set(try? JSONEncoder().encode(w), forKey: k) }
        UserDefaults.standard.set(try? JSONEncoder().encode(waiting), forKey: "waiting")
    }
    private var no: Set<String> = []            // what the server keeps out
    private var byKey: [String: Song] = [:]
    private var fetched = Date.distantPast
    private var reading: Server.Pass?           // for whom the library is being read right now
    private let file = URL.applicationSupportDirectory.appending(path: "home.json")

    /// Today's page by itself, small enough to be read before the first frame is drawn.
    private struct Front: Codable { let uid: String, date: String, today: [Song], kinds: [String: String], playlist: String? }
    private let front = URL.applicationSupportDirectory.appending(path: "front.json")

    init() {
        guard let me = Server.shared.pass else { return }
        guard let d = try? Data(contentsOf: front), let f = try? JSONDecoder().decode(Front.self, from: d), f.uid == me.uid else { return }
        date = f.date; today = f.today; kinds = f.kinds; playlist = f.playlist
        for s in f.today { songs[s.v] = s }
    }

    // MARK: reading

    func open() async {
        guard Server.shared.pass != nil else { stage = .signedOut; return }
        if stage == .empty || stage == .signedOut {
            stage = .loading
            let file = file
            if let (h, asked) = await Task.detached(operation: { () -> (Home, Date)? in
                guard let d = try? Data(contentsOf: file), let h = try? JSONDecoder().decode(Home.self, from: d) else { return nil }
                return (h, (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ?? .distantPast)
            }).value, stage == .loading { take(h, asked: asked); stage = .ready }
        }
        await refresh()
    }

    func refresh(force: Bool = false) async {
        let stale = Date.now.timeIntervalSince(fetched) > 900 || date != Day.string(.now)
        guard force || stale else { return await send() }
        let asker = Server.shared.pass, asked = Date.now
        guard let asker, reading != asker else { return }       // one at a time
        reading = asker
        defer { if reading == asker { reading = nil } }
        do {
            let d = try await Server.shared.data(URLRequest(url: Server.shared.origin.appending(path: "api/home")))
            let h = try await Task.detached { try JSONDecoder().decode(Home.self, from: d) }.value
            guard Server.shared.pass == asker else { return }       // they signed out meanwhile
            fetched = .now
            take(h, asked: asked)
            stage = .ready
            let file = file
            await Task.detached {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? d.write(to: file, options: .atomic)
                try? FileManager.default.setAttributes([.modificationDate: asked], ofItemAtPath: file.path)
            }.value
            if Server.shared.pass != asker { try? FileManager.default.removeItem(at: file) }
        } catch Trouble.signedOut {
            if Server.shared.pass == asker { forget() }
            return
        } catch is CancellationError {
        } catch {
            if stage != .ready { stage = .failed }
        }
        await send()
    }

    /// The server's answer to a question asked at a certain time.
    func take(_ h: Home, asked: Date = .now) {
        var by: [String: Song] = [:], keys: [String: Song] = [:], own: [Song] = [], count: [String: Int] = [:]
        for s in h.songs {
            by[s.v] = s
            guard s.k == "mine" || s.k == "like" else { continue }
            if keys[s.key] != nil { continue }
            keys[s.key] = s
            own.append(s)
            for l in s.lanes { count[l, default: 0] += 1 }
        }
        for (v, s) in songs where by[v] == nil {    // songs met in the catalogue stay known, no longer as theirs
            var s = s
            if s.k == "mine" || s.k == "like" { s.k = "cat"; s.at = nil }
            by[v] = s
        }
        songs = by
        byKey = keys
        mine = own.sorted { ($0.at ?? "") > ($1.at ?? "") }
        lanes = h.lanes
        laneCount = count
        kinds = Dictionary(h.today.map { ($0.v, $0.kind) }) { a, _ in a }
        today = h.today.compactMap { by[$0.v] }
        date = h.date
        playlist = h.pid
        no = Set(h.no)
        likes = likes.filter { asked < $1.sent ?? .distantFuture }
        hides = hides.filter { asked < $1.sent ?? .distantFuture }
        save()
        for (v, w) in likes { place(v, w.on) }
        version += 1
        if let me = Server.shared.pass, let d = try? JSONEncoder().encode(Front(uid: me.uid, date: date, today: today, kinds: kinds, playlist: playlist)) {
            try? FileManager.default.createDirectory(at: front.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: front, options: .atomic)
        }
    }

    func forget() {
        let gone = Server.shared.pass
        Server.shared.signOut()
        if let gone { Task { await Server.shared.end(gone) } }
        Player.shared.clear()
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: front)
        songs = [:]; mine = []; today = []; lanes = []; likes = [:]; hides = [:]; no = []; kinds = [:]; laneCount = [:]; date = ""; playlist = nil; byKey = [:]; waiting = [:]; fetched = .distantPast
        save()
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

    private func theirs(_ s: Song?) -> Bool { s?.k == "mine" || s?.k == "like" }
    /// A list may hold an older copy of the song than the shelf does.
    func isLiked(_ s: Song) -> Bool { likes[s.v]?.on ?? theirs(songs[s.v] ?? s) }
    func isHidden(_ s: Song) -> Bool { hides[s.v]?.on ?? no.contains(s.v) }

    func like(_ s: Song, _ on: Bool) {
        let s = songs[s.v] ?? s
        likes[s.v] = Word(on: on)
        if songs[s.v] == nil { songs[s.v] = s }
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
        hides[s.v] = Word(on: on)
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
    private var waiting: [String: Note] = Shelf.saved("waiting")
    private var sending = false

    private func tell(_ path: String, _ body: [String: any Sendable], as name: String) {
        guard let d = try? JSONSerialization.data(withJSONObject: body) else { return }
        waiting[name] = Note(path: path, body: d, at: .now)
        save()
        Task { await send() }
    }

    private func send() async {
        guard !sending, Server.shared.pass != nil else { return }
        sending = true
        var later = Set<String>()                   // refused for now: the others still go
        defer { sending = false }
        while let (name, note) = waiting.filter({ !later.contains($0.key) }).min(by: { $0.value.at < $1.value.at }) {
            var r = URLRequest(url: Server.shared.origin.appending(path: note.path))
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = note.body
            do { _ = try await Server.shared.data(r) } catch Trouble.server(let code) where (400 ..< 500).contains(code) && code != 429 {
                // it will never take this one
            } catch Trouble.server(_) { later.insert(name); continue } catch Trouble.busy(_) { later.insert(name); continue } catch { return }
            guard waiting[name]?.at == note.at else { continue }        // they changed their mind meanwhile: that goes next
            waiting[name] = nil
            let v = String(name.dropFirst(5))
            if name.hasPrefix("like:") { likes[v]?.sent = .now } else { hides[v]?.sent = .now }
            save()
        }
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
