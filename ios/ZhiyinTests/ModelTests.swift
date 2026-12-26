import CoreGraphics
import Foundation
import Testing
@testable import Zhiyin

private func song(_ v: String, _ t: String = "A", by: String = "X", _ more: String = "") -> Song {
    try! JSONDecoder().decode(Song.self, from: Data(#"{"v":"\#(v)","t":"\#(t)","a":[["\#(by)",null]]\#(more.isEmpty ? "" : "," + more)}"#.utf8))
}
private func sound(_ x: [Int8]) -> String { #""z":"\#(Data(x.map { UInt8(bitPattern: $0) }).base64EncodedString())""# }

struct ModelTests {
    @Test func namesKeepTheirQuietSideApart() {
        #expect(Names.split("Best Part (feat. H.E.R.)") == ("Best Part", "feat. H.E.R."))
        #expect(Names.split("世界の秘密 - Sekai no Himitsu").0 == "世界の秘密")
        #expect(Names.split("(You) Drive Me Crazy") == ("(You) Drive Me Crazy", ""))
        #expect(Names.split("XOXO (feat. Tabber & Rad Museum) (Live)").1 == "feat. Tabber & Rad Museum · Live")
    }

    @Test func scriptsWidthsAndSpacesFold() {
        #expect(fold("後來") == fold("后来"))
        #expect(fold("Ｄｅａｎ  Fuji!") == "deanfuji")
    }

    @Test func aSongKeepsTheShapeTheServerGives() throws {
        let s = song("abc", "愛人", by: "方大同", #""d":217,"al":["橙月","MPRE1"],"at":"2021-12-24","l":["cn_rnb"],"n":3"#)
        #expect(s.al?.id == "MPRE1" && s.plays == 3 && s.lanes == ["cn_rnb"] && s.k == "cat")
        #expect(try JSONDecoder().decode(Song.self, from: JSONEncoder().encode(s)).a == s.a)
    }

    @Test func noArtistTwiceInARowWhenThereAreOthers() {
        let all = (0 ..< 40).map { song("v\($0)", "T\($0)", by: "artist \($0 % 10)") }
        for _ in 0 ..< 400 {      // it once failed one time in eighty
            let o = Mix.ordered(all)
            #expect(Set(o).count == 40)
            #expect(!zip(o.prefix(30), o.dropFirst()).contains { $0.artist == $1.artist })
        }
    }

    @Test func aKindMixesInWhatIsNew() {
        let own = (0 ..< 8).map { song("o\($0)", by: "a\($0)") }, new = (0 ..< 3).map { song("n\($0)", by: "b\($0)") }
        let m = Mix.kind(own, new)
        #expect(m.count == 11 && m[3].v.hasPrefix("n") && m[8].v.hasPrefix("n"))
        #expect(Mix.kind([], new).count == 3)
    }

    @Test func soundsAlikeAreNear() {
        let a = song("s1", "A", by: "X", sound([100, 0, 0])), b = song("s2", "B", by: "X", sound([90, 10, 0])), c = song("s3", "C", by: "X", sound([0, 0, 100]))
        #expect(Mix.near(a, b) > 0.9 && Mix.near(a, c) < 0.1)
    }

    @Test func thisWeekPicksOnePerEarlierYear() {
        let now = Day.date("2026-12-26")!
        let m = Mix.thisWeek([song("a", "A", by: "X", #""at":"2024-12-24""#), song("b", "B", by: "Y", #""at":"2024-07-01""#),
                              song("c", "C", by: "Z", #""at":"2022-12-30""#), song("d", "D", by: "W", #""at":"2026-12-25""#)], now)
        #expect(m.map(\.song.v) == ["a", "c"] && m[0].year == 2024 && m[0].day == 24)
    }

    @Test func quietStaysTheSameAllDay() {
        let now = Day.date("2026-12-26")!
        let all = (0 ..< 60).map { song(String(format: "q%02d", $0), "T", by: "a\($0)", #""ty":"ATV","at":"2020-01-01","last":"2025-01-01""#) }
        let one = Mix.quiet(all, now, except: ["q00"])
        #expect(one == Mix.quiet(all.shuffled(), now, except: ["q00"]) && one.count == 14 && !one.map(\.v).contains("q00"))
    }

    @Test func sleevesAreAskedForAtTheSizeShown() {
        #expect(Covers.address("https://x.googleusercontent.com/a=w{s}-h{s}-l90-rj", 144)?.absoluteString == "https://x.googleusercontent.com/a=w160-h160-l90-rj")
        #expect(Covers.address("https://i.ytimg.com/vi/K/hq720.jpg", 400)?.absoluteString == "https://i.ytimg.com/vi/K/hq720.jpg")
    }

    /// An upright photo between two flat colours is cut on its own side; a photo with an edge in it stays whole.
    @Test func aPhotoSetInAColourLosesTheColour() {
        func picture(_ paint: (Int, Int) -> (Double, Double, Double)) -> CGImage {
            let n = 400, c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            for y in stride(from: 0, to: n, by: 4) { for x in stride(from: 0, to: n, by: 4) { let p = paint(x, y); c.setFillColor(red: p.0, green: p.1, blue: p.2, alpha: 1); c.fill(CGRect(x: x, y: y, width: 4, height: 4)) } }
            return c.makeImage()!
        }
        func skin(_ x: Int, _ y: Int) -> Double { 0.3 + 0.2 * sin(Double(x) / 37) + 0.2 * cos(Double(y) / 29) }
        let left = Covers.joined(picture { x, y in x < 100 ? (0.8, 0.5, 0.1) : (skin(x, y), 0.3, skin(y, x)) })
        let l = left ?? .zero
        #expect(abs(l.minX - 104) < 8 && l.minY == 0 && abs(l.width - 296) < 8 && abs(l.maxX - 400) <= 1)
        let right = Covers.joined(picture { x, y in x >= 320 ? (0.1, 0.1, 0.2) : (skin(x, y), 0.6, skin(y, x)) })
        let r = right ?? .zero
        #expect(r.minX == 0 && abs(r.width - 316) < 8)
        #expect(Covers.joined(picture { x, y in (skin(x, y), 0.4, skin(y, x)) }) == nil)
        #expect(Covers.joined(picture { x, y in x < 100 ? (skin(y * 5, x * 7), 0.1, skin(x * 9, y * 3)) : (0.9, skin(x, y), 0.9) }) == nil)     // a wall beside a person
    }

    @Test func clocks() { #expect(clock(217.4) == "3:37" && clock(-2) == "0:00") }

    @Test func whatWasPlayingComesBack() {
        let all = (0 ..< 90).map { song("v\($0)") }
        Kept(all, 50, 61.4).write()
        let k = Kept.read()
        #expect(k?.songs.count == 60 && k?.at == 61 && k.map { $0.songs[$0.index].v } == "v50")
        #expect(Kept.read(now: .now.addingTimeInterval(13 * 3600)) == nil)
        Kept.forget()
        #expect(Kept.read() == nil)
    }

    // MARK: what they said, against what the server still says

    private func forget() { for k in ["waiting", "likes", "hides"] { UserDefaults.standard.removeObject(forKey: k) } }

    private func home(_ songs: [(String, String)], no: [String] = []) -> Home {
        let all = songs.map { #"{"v":"\#($0.0)","t":"\#($0.0)","a":[["X",null]],"k":"\#($0.1)"}"# }.joined(separator: ",")
        return try! JSONDecoder().decode(Home.self, from: Data(#"{"date":"2026-12-26","pid":null,"today":[],"lanes":[],"songs":[\#(all)],"no":[\#(no.map { "\"\($0)\"" }.joined(separator: ","))],"country":null}"#.utf8))
    }

    @Test @MainActor func aLikeOutlivesAnOlderAnswer() {
        let shelf = Shelf(), old = song("n1")
        defer { forget() }
        shelf.take(home([("n1", "new"), ("m1", "mine")]))
        shelf.like(old, true)
        shelf.like(song("m1"), false)
        #expect(shelf.isLiked(old) && shelf.mine.map(\.v) == ["n1"])
        shelf.take(home([("n1", "new"), ("m1", "mine")]))            // it wasn't told yet
        #expect(shelf.isLiked(old) && shelf.mine.map(\.v) == ["n1"])
        let next = Shelf()                                          // closed and opened again, with the old copy from disk
        next.take(home([("n1", "new"), ("m1", "mine")]), asked: .distantPast)
        #expect(next.isLiked(old) && !next.isLiked(song("m1")) && next.mine.map(\.v) == ["n1"])
    }

    @Test @MainActor func whatTheServerNoLongerListsIsNoLongerTheirs() {
        let shelf = Shelf()
        shelf.take(home([("m1", "mine"), ("m2", "mine")]))
        shelf.take(home([("m2", "mine")]))
        #expect(!shelf.isLiked(song("m1")) && shelf.songs["m1"]?.k == "cat" && shelf.mine.map(\.v) == ["m2"])
    }

    @Test @MainActor func aSongPutAwayStaysAway() {
        let shelf = Shelf()
        defer { forget() }
        shelf.take(home([("m1", "mine"), ("m2", "mine")], no: ["m2"]))
        #expect(shelf.isHidden(song("m2")))
        shelf.hide(song("m1"), true)
        shelf.hide(song("m2"), false)
        shelf.take(home([("m1", "mine"), ("m2", "mine")], no: ["m2"]))
        #expect(shelf.isHidden(song("m1")) && !shelf.isHidden(song("m2")))
    }

    @Test @MainActor func anySongCanGoNextEvenOneAlreadyThere() {
        Kept.forget()
        let p = Player(), all = (0 ..< 5).map { song("q\($0)") }
        p.ready(all)
        p.putNext(all[3])
        #expect(p.queue.map(\.v) == ["q0", "q3", "q1", "q2", "q4"] && p.current == all[0])
        p.putNext(all[0])
        #expect(p.current == all[0] && p.queue.filter { $0 == all[0] }.count >= 1)
        p.dismiss(all[1])
        #expect(!p.queue.contains(all[1]) && p.current == all[0])
        p.notice?.undo?()
        #expect(p.queue.contains(all[1]))
        forget()
    }

    /// Every song has its place, a year is where the page says it is, and only what is near the screen is drawn.
    @Test func theWallKnowsItsPlaces() {
        let a = (0 ..< 20).map { song("a\($0)") }, b = (0 ..< 4).map { song("b\($0)") }
        let groups = [Wall.Group(id: "2026-10", title: "October", year: "2026", songs: a), Wall.Group(id: "2025-03", title: "March", year: "2025", songs: b)]
        for d in 0 ... 3 {
            let w = Wall(groups, density: d, width: 353) { $0 * 1.2 }, n = Wall.across[d]
            #expect(w.spots.count == 24 && w.heads.count == 2)
            #expect(w.spots.allSatisfy { $0.x >= 0 && $0.x + w.side <= 353 })
            #expect(w.spots[n].y > w.spots[0].y && w.spots[n].x == 0)
            #expect(w.heads[1].y > w.spots[19].y + w.row, "a month begins under the last one's songs")
            #expect(w.spots[20].y > w.heads[1].y)
            #expect(abs(w.height - w.spots[23].y - w.row) < 0.01, "the page ends where its last song does")
            #expect(w.head(at: w.heads[1].y)?.year == "2025" && w.head(at: 0)?.year == "2026")
            let s = w.spots[7]
            #expect(w.near(s.x + w.side / 2, s.y + w.row / 2)?.id == s.id)
            #expect(w.spots([s.y ... s.y + 1]).contains(s))
            #expect(w.spots([0 ... 9999, s.y ... s.y + 1]).map(\.id) == w.spots.map(\.id), "two parts that meet are drawn once")
        }
    }
}
