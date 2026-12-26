import Foundation
import MediaPlayer
import Testing
@testable import Zhiyin

/// Apple's player, as its documentation and header describe it: a queue that goes on without the app, and at its end is
/// back at its first song, waiting.
private final class Pretend: Deck {
    var changed: (() -> Void)?
    var on = false, at = 0.0
    var queue: [String] = [], i = 0, loads: [String] = [], sets = 0
    var refuse: [String: Error] = [:], broken = 0, hang = false, slow = false, swaps: [String: String] = [:], drops: Set<String> = []
    var song: (id: String, index: Int?, length: Double)? { queue.indices.contains(i) ? (queue[i], i, 200) : nil }

    func load(_ id: String) async throws {
        loads.append(id)
        if hang { try await Task.sleep(for: .seconds(60)) }
        if let e = refuse[id] { throw e }
        queue = [id]; i = 0; at = 0; on = false
    }
    func follow(_ k: Int, with ids: [String]) async throws -> [String] {
        if slow { try await Task.sleep(for: .milliseconds(60)) }
        if broken > 0 { broken -= 1; throw MPError(.unknown) }
        sets += 1
        queue = Array(queue.prefix(k + 1)) + ids.filter { !drops.contains($0) }.map { swaps[$0] ?? $0 }
        return queue
    }
    func play() { on = true; changed?() }
    func pause() { on = false; changed?() }
    func stop() { on = false; queue = []; changed?() }

    /// What happens with the phone asleep: nobody is told.
    func sleep(songs n: Int, at t: Double = 12) { if i + n < queue.count { i += n; at = t } else { i = 0; at = 0; on = false } }
}

@Suite(.serialized) @MainActor struct PlayTests {
    private func song(_ v: String, am: String? = "", _ d: Double = 200) -> Song {
        let id = am == "" ? "a\(v)" : am
        return try! JSONDecoder().decode(Song.self, from: Data(#"{"v":"\#(v)","t":"\#(v)","a":[["X",null]],"k":"mine","d":\#(d)\#(id.map { ",\"am\":\"\($0)\"" } ?? "")}"#.utf8))
    }
    private func songs(_ n: Int) -> [Song] { (0 ..< n).map { song("s\($0)") } }

    private static var kept: AppleMusic?
    private var engine: AppleMusic { get { Self.kept! } nonmutating set { Self.kept = newValue } }

    private final class Log { var all: [String] = []; var now = Date(timeIntervalSince1970: 1_800_000_000) }
    private func player(_ deck: Pretend, spare: Pretend? = nil, find: ((Song, Bool) async -> Catalog.Answer)? = nil, door: AppleMusic.Door = .open, patience: Double = 25) -> (Player, Log) {
        let e = AppleMusic(deck: deck, spare: spare.map { s in { s } }, find: find, door: { door }), log = Log()
        engine = e
        e.patience = patience; e.wall = { log.now }
        let p = Player([.apple: e], .apple)
        p.wall = { log.now }
        p.record = { b in log.all.append("\(b["vid"]!!) \(b["ev"]!!)") }
        return (p, log)
    }
    private func settle(_ until: () -> Bool = { false }) async { for _ in 0 ..< 60 where !until() { try? await Task.sleep(for: .milliseconds(10)) } }

    @Test func aPressPlaysThatSongAndHandsOverTheNext() async {
        let deck = Pretend(), (p, log) = player(deck), all = songs(40)
        p.play(all, at: 3)
        #expect(log.all.isEmpty)                                    // nothing sounds yet
        await settle { deck.queue.count > 20 }
        #expect(p.playing && deck.on && deck.queue.first == "as3" && Array(deck.queue.prefix(3)) == ["as3", "as4", "as5"] && deck.queue.count == 31)
        #expect(log.all == ["s3 start"])
        p.clear()
    }

    @Test func theLastPressWins() async {
        let deck = Pretend()
        let (p, _) = player(deck, find: { s, _ in try? await Task.sleep(for: .milliseconds(s.v == "s0" ? 80 : 10)); return .is(s.am!) })
        let all = songs(5)
        p.play(all, at: 0); p.play(all, at: 2)
        await settle()
        #expect(p.current?.v == "s2" && deck.song?.id == "as2" && !deck.loads.contains("as0"))
        p.clear()
    }

    @Test func songsHeardAsleepAreHeard() async {
        let deck = Pretend(), (p, log) = player(deck)
        p.play(songs(20))
        await settle { deck.queue.count > 10 }
        deck.at = 12; p.tick()
        log.now += 188 + 200 * 3 + 12                                // four songs go by, the fifth is at 0:12
        deck.sleep(songs: 4)
        p.tick()
        #expect(p.current?.v == "s4" && p.playing)
        #expect(log.all == ["s0 start", "s0 done", "s1 start", "s1 done", "s2 start", "s2 done", "s3 start", "s3 done", "s4 start"])
        p.clear()
    }

    @Test func skippedOnTheLockScreenIsNotHeard() async {
        let deck = Pretend(), (p, log) = player(deck)
        p.play(songs(20))
        await settle { deck.queue.count > 10 }
        deck.at = 5; p.tick()
        log.now += 6; deck.sleep(songs: 3, at: 1); deck.changed?()
        #expect(p.current?.v == "s3" && log.all == ["s0 start", "s0 skip", "s3 start"])
        p.clear()
    }

    @Test func aSongAppleLacksWasNeverHeard() async {
        let deck = Pretend(); deck.drops = ["as1"]
        let (p, log) = player(deck)
        p.play(songs(6))
        await settle { deck.queue.count > 3 }
        deck.at = 190; p.tick()
        log.now += 12; deck.sleep(songs: 1, at: 2); p.tick()
        #expect(p.current?.v == "s2" && log.all == ["s0 start", "s0 done", "s2 start"])
        p.clear()
    }

    @Test func atTheEndOfWhatAppleHasTheListGoesOn() async {
        let deck = Pretend(); deck.drops = ["as1", "as2"]
        let (p, log) = player(deck), all = songs(5)
        p.play(Array(all.prefix(3)))
        await settle { deck.sets > 0 }
        deck.at = 150; p.tick()
        log.now += 51; deck.on = false; deck.at = 0; p.tick()        // one song in Apple's queue, over: back at its start
        #expect(log.all.prefix(2) == ["s0 start", "s0 done"])
        await settle { deck.loads.count > 1 }
        #expect(p.current?.v == "s1" && deck.loads == ["as0", "as1"])
        p.clear()
    }

    @Test func theEndOfTheListStopsAndCanBePlayedAgain() async {
        let deck = Pretend(), (p, log) = player(deck)
        p.play(songs(2))
        await settle { deck.queue.count == 2 }
        deck.at = 199; p.tick(); log.now += 200 + 5
        deck.sleep(songs: 2); p.tick()
        #expect(!p.playing && log.all == ["s0 start", "s0 done", "s1 start", "s1 done"])
        p.toggle(); await settle { deck.on }
        #expect(p.playing && deck.on)
        p.clear()
    }

    @Test func openedLongAfterTheMusicEndedItStaysQuiet() async {
        let deck = Pretend(), (p, log) = player(deck)
        p.play(songs(45))
        await settle { deck.queue.count == 31 }
        deck.at = 12; p.tick()
        log.now += 31 * 200 + 8 * 3600; deck.sleep(songs: 40); p.tick()
        await settle { deck.loads.count == 2 }
        #expect(p.current?.v == "s31" && !p.playing && !deck.on && log.all.count == 62 && log.all.last == "s30 done")
        p.toggle(); await settle { deck.on }
        #expect(p.playing && deck.song?.id == "as31" && log.all.last == "s31 start")
        p.clear()
    }

    @Test func pausingFromTheLockScreenIsNotTheEnd() async {
        let deck = Pretend(), (p, _) = player(deck)
        p.play(songs(3))
        await settle { deck.queue.count == 3 }
        deck.at = 60; p.tick()
        deck.pause()
        #expect(!p.playing && p.current?.v == "s0")
        p.toggle()
        #expect(p.playing && deck.on)
        p.seek(0); p.toggle(); p.tick()                             // paused at the very start
        #expect(!p.playing && p.current?.v == "s0")
        p.clear()
    }

    @Test func changingWhatComesNeverTouchesTheSong() async {
        let deck = Pretend(); deck.slow = true
        let (p, log) = player(deck), all = songs(6)
        p.play(all)
        await settle { deck.queue.count == 6 }
        p.putNext(all[4]); p.notice = nil
        p.dismiss(all[1]); p.notice?.undo?()                         // undone before Apple took it
        await settle()
        #expect(deck.queue == ["as0", "as4", "as1", "as2", "as3", "as5"] && deck.loads == ["as0"] && log.all == ["s0 start"])
        p.clear(); for k in ["waiting", "likes", "hides"] { UserDefaults.standard.removeObject(forKey: k) }
    }

    @Test func aHandOverThatFailsIsTriedAgain() async {
        let deck = Pretend(); deck.broken = 1
        let (p, _) = player(deck)
        p.play(songs(4))
        for _ in 0 ..< 30 where deck.queue.count < 4 { try? await Task.sleep(for: .milliseconds(100)) }
        #expect(deck.queue.count == 4)
        p.clear()
    }

    @Test func anotherCopyOfASongIsStillThatSong() async {
        let deck = Pretend(); deck.swaps = ["as2": "library-7"]
        let (p, log) = player(deck)
        p.play(songs(5))
        await settle { deck.queue.count == 5 }
        deck.at = 195; p.tick(); log.now += 210; deck.sleep(songs: 2); p.tick()
        #expect(p.current?.v == "s2")
        p.clear()
    }

    @Test func twoVideosOfOneRecording() async {
        let deck = Pretend(), (p, log) = player(deck)
        p.play([song("one", am: "a1"), song("b", am: "a2"), song("two", am: "a1"), song("c", am: "a3")])
        await settle { deck.queue.count == 3 }
        deck.changed?(); p.tick()
        #expect(deck.queue == ["a1", "a2", "a3"] && p.current?.v == "one" && log.all == ["one start"])
        p.clear()
    }

    @Test func whatCannotPlaySaysWhy() async {
        let deck = Pretend(); deck.refuse = ["as0": MPError(.networkConnectionFailed)]
        let (p, _) = player(deck)
        p.play(songs(3)); await settle { !p.playing }
        #expect(!p.playing && p.current?.v == "s0" && p.notice?.text == String(localized: "没有连上 Apple Music，稍后再试"))
        deck.refuse = [:]; p.toggle(); await settle { deck.on }
        #expect(p.playing && deck.song?.id == "as0")
        p.clear()

        let bare = Pretend(); bare.refuse = ["as0": MPError(.notFound)]
        let (q, _) = player(bare)
        q.play(songs(3)); await settle { bare.on }
        #expect(q.playing && q.current?.v == "s1")
        q.clear()
    }

    @Test func aPressThatNeverSoundsIsNotCalledPlaying() async {
        let deck = Pretend(); deck.hang = true
        let (p, log) = player(deck, patience: 0.2)
        p.play(songs(3))
        #expect(p.playing)
        await settle { !p.playing }
        #expect(!p.playing && p.notice != nil && log.all.isEmpty)
        p.clear()
    }

    @Test func movingOverMissingSongsWhilePausedStaysPaused() async {
        let deck = Pretend()
        let (p, _) = player(deck, find: { s, _ in s.v == "s1" ? .none : .is(s.am!) })
        p.play([song("s0"), song("s1", am: nil), song("s2"), song("s3")]); await settle { deck.queue.count == 3 }
        #expect(deck.queue == ["as0", "as2", "as3"])
        p.toggle()
        #expect(!p.playing && !deck.on)
        p.clear()
    }

    @Test func nextOnTheLastSongStopsTheSound() async {
        let deck = Pretend(), (p, _) = player(deck)
        p.play(songs(1)); await settle { deck.on }
        p.next()
        #expect(!p.playing && !deck.on && p.current?.v == "s0")
        p.clear()
    }

    /// A phone on which Apple's player stands still once the app is left: the Music app's takes over, at the same song and place.
    @Test func stoppedByLeavingItGoesOnInTheOtherPlayer() async {
        let deck = Pretend(), other = Pretend(), (p, log) = player(deck, spare: other), was = UserDefaults.standard.object(forKey: "deck.outside")
        defer { UserDefaults.standard.set(was, forKey: "deck.outside") }
        p.play(songs(20), at: 2)
        await settle { deck.queue.count > 10 }
        deck.at = 61; engine.away()
        deck.on = false; deck.at = 62; log.now += 600                // nobody was told
        p.tick(); engine.home()
        await settle { other.on && other.queue.count > 10 }
        #expect(other.on && other.queue.first == "as2" && abs(other.at - 61) < 2 && deck.queue.isEmpty)
        #expect(p.current?.v == "s2" && p.playing)
        p.clear()
    }

    /// Paused by hand on the lock screen, later in the song: that is what they wanted.
    @Test func pausedOnTheLockScreenItStaysPaused() async {
        let deck = Pretend(), other = Pretend(), (p, log) = player(deck, spare: other)
        p.play(songs(20))
        await settle { deck.queue.count > 10 }
        deck.at = 20; engine.away()
        deck.on = false; deck.at = 95; log.now += 300
        p.tick(); engine.home()
        await settle()
        #expect(!p.playing && other.loads.isEmpty && deck.queue.first == "as0")
        p.clear()
    }

    @Test func anotherOrderKeepsTheSongsAndCanBeTakenBack() async {
        let deck = Pretend(), (p, _) = player(deck), all = songs(30)
        p.play(all, at: 4)
        await settle { deck.queue.count > 10 }
        let was = p.queue
        p.shuffle()
        #expect(p.current?.v == "s4" && p.queue != was && Set(p.queue) == Set(was) && Array(p.queue.prefix(5)) == Array(was.prefix(5)))
        await settle { deck.queue.dropFirst().first == p.upcoming.first.map { "a" + $0.v } }
        #expect(deck.queue.dropFirst().first == p.upcoming.first.map { "a" + $0.v })
        p.notice?.undo?()
        #expect(p.queue == was)
        p.clear()
    }

    /// Whatever an engine says, music is a clock that goes on: until it does, nothing on the screen may dance.
    @Test func onlyAClockThatGoesOnIsMusic() async {
        let deck = Pretend(), (p, log) = player(deck)
        p.play(songs(5), at: 0)
        #expect(p.playing && !p.sounding)
        await settle { deck.on }
        deck.at = 1; p.tick()
        #expect(p.sounding && !p.waits)
        log.now += 0.5; p.tick()
        #expect(p.sounding && !p.waits)                             // a breath is nothing
        log.now += 1; p.tick()
        #expect(p.playing && p.waits && !p.sounding)
        deck.at = 1.3; p.tick()
        #expect(p.sounding && !p.waits)
        log.now += 5; p.tick(); p.toggle()
        #expect(!p.playing && !p.waits)
        p.clear()
    }

    /// Handed to YouTube Music, going along the list calls nobody; a press on a song does.
    @Test func aListForYouTubeMusicWaitsHere() async {
        let u = await Handing.link(songs(3), at: 40, daily: "PL1")
        #expect(u.absoluteString == "https://music.youtube.com/watch?v=s0&list=PL1&t=40s")
    }

    private func keeping(_ keys: [String], _ body: () async -> Void) async {
        let d = UserDefaults.standard, was = keys.map { d.string(forKey: $0) }
        await body()
        for (k, v) in zip(keys, was) { d.set(v, forKey: k) }
    }
    /// It plays here by itself. What was said to the question the first builds asked sends nobody away.
    @Test func itPlaysHereUnlessTheySayOtherwise() async {
        await keeping(["plays", "source"]) {
            let d = UserDefaults.standard
            d.removeObject(forKey: "plays"); d.removeObject(forKey: "source")
            #expect(Source.kept == .youtube)
            d.set("music", forKey: "source"); #expect(Source.kept == .youtube)
            d.set("apple", forKey: "source"); #expect(Source.kept == .apple)
            d.set("music", forKey: "plays"); #expect(Source.kept == .music)
        }
    }
    /// Choosing the other app opens nothing and loses no place; back here, one press goes on from there.
    @Test func choosingAWayToPlayGoesNowhere() async {
        await keeping(["plays"]) {
            let deck = Pretend(), (p, _) = player(deck)
            p.play(songs(5), at: 1)
            await settle { deck.on }
            deck.at = 42; p.tick()
            p.use(.music)
            #expect(!p.playing && !p.handing && !deck.on && p.current?.v == "s1" && p.elapsed == 42)
            p.next()
            #expect(!p.handing && p.current?.v == "s2", "going along the list calls nobody")
            p.previous(); p.seek(42); p.use(.apple); p.toggle()
            await settle { deck.on }
            #expect(p.playing && p.current?.v == "s1" && Int(deck.at) == 42)
            p.clear()
        }
    }

    /// A page's button is about that page. The same song on another page's list doesn't make it a pause button, and pressed there
    /// the song plays on with that list after it.
    @Test func everyPageHasItsOwnList() async {
        let deck = Pretend(), (p, log) = player(deck), a = songs(6), b = [song("z1"), a[2], song("z2")]
        p.play(a, at: 2, home: "a")
        await settle { deck.on }
        deck.at = 30; p.tick()
        p.play(b, at: 1, home: "b")
        #expect(p.playing && p.current == a[2] && p.home == "b" && p.upcoming.first?.v == "z2" && deck.loads.count == 1, "nothing starts again")
        #expect(log.all == ["s2 start"])
        p.play(b, at: 1, home: "b")
        #expect(!p.playing, "pressed again on its own page it stops")
        p.clear()
    }
    /// Today's button goes on from the song it had got to, also after other lists; the last song of all starts it again.
    @Test func todayGoesOnWhereItWas() async {
        let deck = Pretend(), (p, _) = player(deck), day = songs(5)
        p.play(day, at: 0, home: "today:2027-01-15")
        await settle { deck.on }
        p.next(); p.next()
        p.play([song("x")], home: "find")
        #expect(p.place(in: day, of: "today:2027-01-15") == 2 && p.place(in: day, of: "today:2027-01-16") == 0 && p.place(in: day, of: "a") == 0)
        p.play(day, at: 4, home: "today:2027-01-15")
        #expect(p.place(in: day, of: "today:2027-01-15") == 0)
        p.clear()
        #expect(p.reached == nil)
    }
    /// In the morning the day's list waits in the dock, not last night's song; what sounds, or has only just stopped, stays.
    @Test func aNewDayBringsItsList() async {
        let deck = Pretend(), (p, log) = player(deck), old = songs(5), new = (0 ..< 5).map { song("n\($0)") }
        Kept.forget()
        p.ready(old, day: "2027-01-15")
        p.play(old, at: 3, home: "today:2027-01-15")
        await settle { deck.on }
        p.ready(new, day: "2027-01-16")
        #expect(p.playing && p.current?.v == "s3", "it sounds: nothing is taken away")
        p.toggle(); log.now += 600
        p.ready(new, day: "2027-01-16")
        #expect(p.current?.v == "s3", "ten minutes later it is still theirs")
        log.now += 8 * 3600
        p.ready(new, day: "2027-01-16")
        #expect(p.current?.v == "n0" && !p.playing && !p.started && p.elapsed == 0)
        p.clear()
    }
    /// A song left in its first second is still what they left.
    @Test func whatWasLeftIsLeftThere() async {
        let deck = Pretend(), (p, log) = player(deck)
        p.play([song("x"), song("y")], at: 1, home: "find")
        await settle { deck.on }
        p.toggle()
        let (q, _) = player(Pretend()); q.wall = { log.now + 60 }
        q.ready(songs(5), day: "2027-01-15"); q.ready(songs(4), day: "2027-01-15")
        #expect(q.current?.v == "y")
        p.clear(); q.clear()
    }
    /// How far a list handed over has got.
    @Test func whereYouTubeMusicWouldBe() {
        let t = Date(timeIntervalSince1970: 1_800_000_000), h = Handed(songs: songs(5), at: 100, when: t, home: "")
        #expect(h.now(t + 60) == nil, "straight back")
        #expect(h.now(t + 95) == nil, "still the first song")
        #expect(h.now(t + 150) == 1 && h.now(t + 550) == 3)
        #expect(h.now(t + 4000) == nil, "long past its end")
    }
    @Test func backFromYouTubeMusicTheListIsWhereItGotTo() async {
        let deck = Pretend(), (p, log) = player(deck)
        p.play([song("x")], home: "find")
        Handed(songs: songs(5), at: 0, when: log.now, home: "today:d").write()
        p.toggle(); log.now += 450
        p.offer()
        #expect(p.notice?.undo != nil && p.current?.v == "x", "offered, not done")
        p.notice?.undo?()
        #expect(p.current?.v == "s2" && p.playing && p.home == "today:d" && Handed.read() == nil)
        p.clear()
    }
    /// Under the ground: it says why nothing comes, and goes on by itself when it can; not after a long while.
    @Test func withoutANetworkItWaits() async {
        let deck = Pretend(), (p, log) = player(deck)
        var off = false
        p.offline = { off }
        p.play(songs(5), at: 1)
        await settle { deck.on }
        deck.at = 20; p.tick()
        off = true; log.now += 1; p.tick()
        #expect(p.waits && p.notice != nil && p.notice?.undo == nil)
        p.toggle(); off = false; log.now += 60; p.online()
        #expect(p.playing, "one minute later")
        off = true; log.now += 1; deck.at = 21; p.tick(); log.now += 1; p.tick(); p.toggle(); off = false; log.now += 900; p.online()
        #expect(!p.playing, "a quarter of an hour later it keeps still")
        p.clear()
    }
    /// What they put after the last song is still their list.
    @Test func aSongPutAfterTheLastBelongsToTheList() async {
        let deck = Pretend(), (p, _) = player(deck)
        p.play(songs(2), at: 1, home: "a")
        await settle { deck.on }
        p.putNext(song("y")); p.notice = nil
        p.next()
        #expect(p.current?.v == "y" && p.notice == nil)
        p.clear()
    }
}
