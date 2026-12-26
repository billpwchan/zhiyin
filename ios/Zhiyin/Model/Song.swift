import Foundation
import Synchronization

nonisolated struct Credit: Codable, Hashable, Sendable {
    let name: String
    let id: String?

    init(_ name: String, _ id: String?) { self.name = name; self.id = id }
    init(from decoder: Decoder) throws {   // ["陈奕迅", "UC…"]
        var c = try decoder.unkeyedContainer()
        name = try c.decodeIfPresent(String.self) ?? ""
        id = c.isAtEnd ? nil : try c.decodeIfPresent(String.self)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(name)
        try c.encode(id)
    }
}

/// A song as the server's shelf gives it (zhiyin/shelf.py), under the same short names.
nonisolated struct Song: Codable, Hashable, Identifiable, Sendable {
    let v: String
    let t: String
    let a: [Credit]
    var d: Double = 0
    var c = ""
    var ty = ""
    var s = ""
    var al: Credit?
    var y: Int?
    var am: String?
    var k = "cat"          // mine, like (liked here), new (waiting to be met), cat (from the catalogue)
    var at: String?        // the day they liked it
    var l: [String]?
    var g: String?
    var n: Int?
    var last: String?
    var f: Double?
    var why: String?
    var z: String?

    var id: String { v }

    enum CodingKeys: String, CodingKey { case v, t, a, d, c, ty, s, al, y, am, k, at, l, g, n, last, f, why, z }
    init(from decoder: Decoder) throws {
        let x = try decoder.container(keyedBy: CodingKeys.self)
        v = try x.decode(String.self, forKey: .v)
        t = try x.decode(String.self, forKey: .t)
        a = try x.decode([Credit].self, forKey: .a).filter { !$0.name.isEmpty }
        d = try x.decodeIfPresent(Double.self, forKey: .d) ?? 0
        c = try x.decodeIfPresent(String.self, forKey: .c) ?? ""
        ty = try x.decodeIfPresent(String.self, forKey: .ty) ?? ""
        s = try x.decodeIfPresent(String.self, forKey: .s) ?? ""
        al = try x.decodeIfPresent(Credit.self, forKey: .al)
        y = try x.decodeIfPresent(Int.self, forKey: .y)
        am = try x.decodeIfPresent(String.self, forKey: .am)
        k = try x.decodeIfPresent(String.self, forKey: .k) ?? "cat"
        at = try x.decodeIfPresent(String.self, forKey: .at)
        l = try x.decodeIfPresent([String].self, forKey: .l)
        g = try x.decodeIfPresent(String.self, forKey: .g)
        n = try x.decodeIfPresent(Int.self, forKey: .n)
        last = try x.decodeIfPresent(String.self, forKey: .last)
        f = try x.decodeIfPresent(Double.self, forKey: .f)
        why = try x.decodeIfPresent(String.self, forKey: .why)
        z = try x.decodeIfPresent(String.self, forKey: .z)
    }

    static func == (a: Song, b: Song) -> Bool { a.v == b.v }
    func hash(into h: inout Hasher) { h.combine(v) }

    var plays: Int { n ?? 0 }
    var lanes: [String] { l ?? [] }
    var artist: String { a.first?.name ?? "" }
    var artists: String { a.prefix(2).map(\.name).joined(separator: Say.and) }
    var isTrack: Bool { ty == "ATV" }

    /// "世界の秘密 - Sekai no Himitsu", "Best Part (feat. H.E.R.)": the name, and what stands beside it quietly.
    var name: String { Names.of(self).0 }
    var side: String { Names.of(self).1 }

    /// One song under two videos is one song; its live version or remix is another.
    var key: String {
        let version = side.components(separatedBy: " · ").filter { !$0.isEmpty && !$0.hasPrefix("feat.") }.joined()
        return (name + "|" + version + "|" + artist).lowercased().filter { !$0.isWhitespace }
    }
    func cover(_ px: Int) -> URL? { Covers.address(c, px) }
}

/// Names stand in a row with the marks of the language on the screen.
nonisolated enum Say {
    static let chinese = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") ?? false
    static let comma = chinese ? "，" : ", "
    static let and = chinese ? "、" : ", "
}

nonisolated enum Names {
    private static let known = Mutex<[String: (String, String)]>([:])
    nonisolated(unsafe) private static let gloss = /^(.*[\u{3040}-\u{30ff}\u{3400}-\u{9fff}\u{ac00}-\u{d7af}].*?) - ([\x20-\x7e’]+)$/
    nonisolated(unsafe) private static let bracket = /\s*[(（\[]([^()（）\[\]]+)[)）\]]/
    nonisolated(unsafe) private static let bare = /\s(?:feat|ft)\.?\s*(\S.*)$/.ignoresCase()
    nonisolated(unsafe) private static let feat = /^(feat\.?|ft\.?|with)\s*/.ignoresCase()

    static func of(_ s: Song) -> (String, String) {
        if let k = known.withLock({ $0[s.t] }) { return k }
        let r = split(s.t)
        known.withLock { $0[s.t] = r }
        return r
    }
    static func split(_ title: String) -> (String, String) {
        var t = title, sides: [String] = []
        if let m = t.wholeMatch(of: gloss) { t = String(m.1) }
        for m in t.matches(of: bracket) where m.range.lowerBound > t.startIndex {
            sides.append(String(m.1).replacing(feat, with: "feat. "))
        }
        if !sides.isEmpty {
            let first = t.startIndex
            t = t.replacing(bracket) { $0.range.lowerBound > first ? "" : String($0.0) }
        }
        if let m = t.firstMatch(of: bare), m.range.lowerBound > t.startIndex {   // "Slow Dance feat.BIM", no brackets
            sides.insert("feat. " + m.1, at: 0)
            t = String(t[..<m.range.lowerBound])
        }
        t = t.trimmingCharacters(in: .whitespaces)
        return (t.isEmpty ? title : t, sides.joined(separator: " · "))
    }
}

nonisolated struct Lane: Codable, Hashable, Identifiable, Sendable {
    let k: String, n: String, w: String
    var id: String { k }
}

nonisolated struct Pick: Codable, Hashable, Sendable {
    let v: String, kind: String
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        v = try c.decode(String.self); kind = try c.decode(String.self)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(v); try c.encode(kind)
    }
}

nonisolated struct Home: Codable, Sendable {
    let date: String
    let pid: String?
    let today: [Pick]
    let lanes: [Lane]
    let songs: [Song]
    let no: [String]
    let country: String?
}

nonisolated struct Face: Codable, Hashable, Identifiable, Sendable { let id: String, name: String, thumb: String }
nonisolated struct Release: Codable, Hashable, Identifiable, Sendable { let id: String, kind: String, title: String, year: String, thumb: String }
nonisolated struct Found: Codable, Sendable { let songs: [Song], artists: [Face] }
nonisolated struct ArtistPage: Codable, Sendable { let id: String, name: String, thumb: String, songs: [Song], releases: [Release], related: [Face] }
nonisolated struct AlbumPage: Codable, Sendable { let id: String, title: String, year: String, songs: [Song] }

nonisolated struct Words: Codable, Sendable {
    struct Line: Codable, Hashable, Sendable {
        let t: Double, x: String, tr: String?
        enum CodingKeys: String, CodingKey { case t, x, tr }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            t = try c.decodeIfPresent(Double.self, forKey: .t) ?? 0
            x = try c.decodeIfPresent(String.self, forKey: .x) ?? ""
            tr = try c.decodeIfPresent(String.self, forKey: .tr)
        }
    }
    let found: Bool?
    let lines: [Line]?
    var timed: Bool { lines?.contains { $0.t > 0 } ?? false }
}
