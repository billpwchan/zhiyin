import Foundation
import Synchronization

/// A name as a key, the way the server folds it (zhiyin/text.py): case, width, spacing, punctuation and Chinese script
/// don't matter, so 後來 finds 后来.
nonisolated func fold(_ s: String) -> String {
    let wide = s.precomposedStringWithCompatibilityMapping.lowercased()
    let simple = wide.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? wide
    return String(simple.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
}

nonisolated enum Day {
    private static let cal = Calendar.current
    private static let iso: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static let parsed = Mutex<[String: Date]>([:])

    static func date(_ s: String?) -> Date? {
        guard let s, s.count >= 7 else { return nil }
        if let d = parsed.withLock({ $0[s] }) { return d }
        let d = iso.date(from: s.count == 7 ? s + "-01" : String(s.prefix(10)))
        if let d { parsed.withLock { $0[s] = d } }
        return d
    }
    static func string(_ d: Date) -> String { iso.string(from: d) }
    static func ago(_ s: String?, _ now: Date = .now) -> Double {
        guard let d = date(s) else { return 400 }
        return now.timeIntervalSince(d) / 86400
    }
    static func parts(_ s: String) -> (y: Int, m: Int, d: Int) {
        let p = s.split(separator: "-").compactMap { Int($0) }
        return (p.first ?? 0, p.count > 1 ? p[1] : 1, p.count > 2 ? p[2] : 1)
    }
}
