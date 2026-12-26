import Accelerate
import Foundation
import Synchronization

/// Orders worth listening to, made on the phone.
nonisolated enum Mix {
    private static let vectors = Mutex<[String: [Float]]>([:])

    private static func vector(_ s: Song) -> [Float]? {
        guard let z = s.z else { return nil }
        if let v = vectors.withLock({ $0[s.v] }) { return v }
        guard let d = Data(base64Encoded: z) else { return nil }
        var v = d.map { Float(Int8(bitPattern: $0)) }
        let len = sqrt(vDSP.sumOfSquares(v))
        if len > 0 { v = vDSP.divide(v, len) }
        let made = v
        vectors.withLock { $0[s.v] = made }
        return made
    }

    static func near(_ a: Song?, _ b: Song) -> Float {
        guard let a, let x = vector(a), let y = vector(b), x.count == y.count else { return 0.1 }
        return vDSP.dot(x, y)
    }

    /// Each song sounds close to the one before it; what hasn't been heard in a while comes up more, and no artist twice
    /// within eight.
    static func ordered(_ from: [Song], first: Song? = nil, limit: Int = 60) -> [Song] {
        var left = from.filter { $0 != first }, out = first.map { [$0] } ?? []
        while !left.isEmpty, out.count < limit {
            let prev = out.last, recent = Set(out.suffix(8).map(\.artist))
            var best = 0, score = -Float.infinity
            // a long list is sampled; a short one is looked through, or the only other artist left could be missed
            for k in 0 ..< min(46, left.count) {
                let i = left.count > 46 ? Int.random(in: 0 ..< left.count) : k, s = left[i]
                var w = 1.3 * near(prev, s) + 0.5 * Float(min(1, Day.ago(s.last) / 60))
                w += 0.12 * Float(min(6, s.plays)) + 0.5 * Float.random(in: 0 ..< 1) - (recent.contains(s.artist) ? 2 : 0) - (prev?.artist == s.artist ? 2 : 0)
                if w > score { score = w; best = i }
            }
            out.append(left.remove(at: best))
        }
        return out
    }

    /// One kind of music: theirs, with a new song among every four.
    static func kind(_ own: [Song], _ new: [Song]) -> [Song] {
        let base = ordered(own), extra = ordered(new, limit: 20)
        var out: [Song] = [], k = 0
        for (i, s) in base.enumerated() {
            out.append(s)
            if i % 4 == 2, k < extra.count { out.append(extra[k]); k += 1 }
        }
        return out + extra.dropFirst(k)
    }

    /// What follows when a list runs out: songs of theirs beside the last one.
    static func onward(_ last: Song, _ mine: [Song], used: Set<String>) -> [Song] {
        let lane = last.lanes.first
        let near = mine.filter { !used.contains($0.v) && (lane == nil || $0.lanes.contains(lane!)) }
        return Array(ordered(near.count > 20 ? near : mine.filter { !used.contains($0.v) }, first: last, limit: 26).dropFirst())
    }

    // MARK: today's shelves

    struct Memory: Identifiable { let song: Song; let year: Int, month: Int, day: Int; var id: String { song.v } }

    /// The like made nearest this day in each earlier year.
    static func thisWeek(_ mine: [Song], _ now: Date) -> [Memory] {
        let cal = Calendar.current, c = cal.dateComponents([.year, .month, .day], from: now)
        guard let y = c.year else { return [] }
        return stride(from: y - 1, through: 2010, by: -1).compactMap { yy in
            guard let t0 = cal.date(from: DateComponents(year: yy, month: c.month, day: c.day)) else { return nil }
            func far(_ s: Song) -> Double {
                let off = abs((Day.date(s.at) ?? .distantPast).timeIntervalSince(t0)) / 86400
                return off - 3.5 * Double(min(s.plays, 6)) - (s.isTrack ? 7 : 0)
            }
            let near = mine.filter { s in (Day.date(s.at).map { abs($0.timeIntervalSince(t0)) < 20 * 86400 } ?? false) && s.d < 480 }
            return near.min { far($0) < far($1) }.map { let p = Day.parts($0.at!); return Memory(song: $0, year: p.y, month: p.m, day: p.d) }
        }
    }

    /// Liked long ago and not heard for months; the same ones all day.
    static func quiet(_ mine: [Song], _ now: Date, except: Set<String>) -> [Song] {
        let c = Calendar.current.dateComponents([.year, .dayOfYear], from: now)
        var seed = UInt64((c.year ?? 0) * 400 + (c.dayOfYear ?? 0))
        func luck() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 33) / Double(UInt64(1) << 31) }
        return mine.filter { $0.isTrack && Day.ago($0.at, now) > 500 && Day.ago($0.last, now) > 150 && !except.contains($0.v) }
            .sorted { $0.v < $1.v }
            .map { (luck() + 0.06 * Double(min(6, $0.plays)), $0) }.sorted { $0.0 > $1.0 }.prefix(14).map(\.1)
    }

    /// This year's songs by people they already love, waiting to be met.
    static func released(_ new: [Song], _ mine: [Song], _ now: Date) -> [Song] {
        let y = Calendar.current.component(.year, from: now)
        let love = Dictionary(mine.map { ($0.artist, 1) }, uniquingKeysWith: +)
        return new.filter { ($0.y ?? 0) >= y - (Calendar.current.component(.month, from: now) < 3 ? 1 : 0) && love[$0.artist] != nil }
            .sorted { (love[$0.artist]!, $0.v) > (love[$1.artist]!, $1.v) }.prefix(14).map(\.self)
    }
}
