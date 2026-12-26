import XCTest

/// Walks the whole app with real taps, swipes and pinches against a local server, and keeps a picture of every step in
/// the folder named by TEST_RUNNER_SHOTS.
final class Walk: XCTestCase {
    @MainActor static var app = XCUIApplication()
    @MainActor private var app: XCUIApplication { Self.app }
    private let env = ProcessInfo.processInfo.environment

    @MainActor private func open(_ more: [String] = [], signedIn: Bool = true) {
        let a = XCUIApplication()
        a.launchArguments = (more.contains("-plays") || more.contains("-source") ? [] : ["-plays", "youtube"]) + ["-zy.origin", env["ORIGIN"] ?? "http://localhost:8853"] + (signedIn ? ["-zy.uid", "bill"] : []) + (env["ARGS"]?.split(separator: " ").map(String.init) ?? []) + more
        a.launch()
        Self.app = a
    }
    @MainActor private func shot(_ name: String, after s: Double = 0.7) {
        Thread.sleep(forTimeInterval: s)
        let d = XCUIScreen.main.screenshot()
        if let dir = env["SHOTS"] { try? d.pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(env["TAG"] ?? "")\(name).png")) }
    }
    @MainActor private func tab(_ i: Int) { app.buttons.matching(NSPredicate(format: "label IN %@", [["今天", "Today"], ["我的音乐", "我的音樂", "My music"], ["搜索", "搜尋", "Search"]][i])).firstMatch.tap() }
    @MainActor private func press(_ names: String...) { app.buttons.matching(NSPredicate(format: "label IN %@", names)).firstMatch.tap() }
    @MainActor private func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }

    /// The song's line in the dock, on any phone: just over the tabs.
    @MainActor private var line: XCUICoordinate {
        let t = app.buttons.matching(NSPredicate(format: "label IN %@", ["今天", "Today"])).firstMatch.frame, card = has("暂停", "暫停", "Pause")      // the card: beside YouTube's window, over the buttons
        return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 262, dy: t.minY - (card ? 165 : 26)))
    }

    /// The first kind of music on the page, wherever this phone puts it.
    @MainActor private func kind() { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "东京律动")).firstMatch.tap() }
    /// Two fingers in the middle of the page, as far apart as a hand's.
    @MainActor private func pinch(_ by: CGFloat) {
        let h = app.frame.height, wide = app.frame.width
        // apart: from the middle of the page outwards. Together: over one song, or a finger would start on the bar below
        var r = app.scrollViews.allElementsBoundByIndex.first { $0.frame.height > h * 0.6 && $0.isHittable }
        if by < 1 {
            // every question about an element looks again at the whole page: ask once
            var best: (w: CGFloat, y: CGFloat, name: String) = (0, 0, "")
            func look(_ e: any XCUIElementSnapshot) {
                let f = e.frame
                if e.elementType == .button, f.minY > h * 0.2, f.maxY < h * 0.78, f.minX >= 0, f.maxX <= wide, f.height > 40, f.width > best.w, !e.label.isEmpty { best = (f.width, f.minY, e.label) }
                e.children.forEach(look)
            }
            if let page = try? app.snapshot() { look(page) }
            if best.w == 0 { app.swipeUp(velocity: .slow); Thread.sleep(forTimeInterval: 1); if let page = try? app.snapshot() { look(page) } }      // a small phone: the songs are further down
            r = app.buttons.matching(NSPredicate(format: "label == %@", best.name)).allElementsBoundByIndex.first { abs($0.frame.width - best.w) < 1 && abs($0.frame.minY - best.y) < 1 }      // the same song may be on another page too
            XCTAssertNotNil(r, "a song to pinch")
        }
        r?.pinch(withScale: min(max(by, 0.5), 2.1), velocity: by < 1 ? -2 : 3)
    }

    @MainActor func testPages() {
        open(); continueAfterFailure = true
        shot("01-today", after: 6)
        app.swipeUp(); shot("02-today-down", after: 2)
        app.swipeUp(); shot("03-today-end", after: 2)
        tab(1); shot("04-music", after: 2.5)
        app.swipeUp(); shot("05-music-down", after: 2)
        pinch(0.5); shot("06-music-5", after: 1.5)
        pinch(0.5); shot("07-music-9", after: 1.5)
        for _ in 0 ..< 3 { pinch(2.4) }; shot("08-music-rows", after: 1.5)
        pinch(0.5)
        tab(1); shot("09-music-top", after: 1.2)
        kind(); shot("10-kind", after: 2)
        at(0.0, 0.5).press(forDuration: 0.05, thenDragTo: at(0.9, 0.5)); shot("11-back", after: 1)
        XCTAssertFalse(has("返回", "Back"), "a swipe from the edge goes back")
        tab(2); shot("12-search", after: 1.5)
        app.textFields.firstMatch.tap(); app.typeText("dean"); shot("13-search-dean", after: 5)
        app.swipeUp(); shot("14-search-more", after: 1)
    }

    @MainActor private func has(_ names: String...) -> Bool { app.buttons.matching(NSPredicate(format: "label IN %@", names)).allElementsBoundByIndex.contains { $0.isHittable } }

    /// The two gestures that are only fingers: a pinch on the songs, a swipe from the edge.
    @MainActor func testHands() {
        open(); continueAfterFailure = true
        Thread.sleep(forTimeInterval: 5); tab(1); Thread.sleep(forTimeInterval: 1.5)
        let size = app.buttons.matching(NSPredicate(format: "label IN %@", ["一行放几首", "一行放幾首", "Songs per row"])).firstMatch
        XCTAssert(size.exists, "the size button is there")
        shot("40-before")
        func across() -> String { size.value as? String ?? "" }
        for _ in 0 ..< 3 { pinch(2.4); Thread.sleep(forTimeInterval: 0.6) }
        XCTAssertEqual(across(), "1", "three times apart: one in a line")
        for n in ["3", "5", "9"] { pinch(0.5); Thread.sleep(forTimeInterval: 0.6); XCTAssertEqual(across(), n, "together: more in a line") }
        pinch(0.4); shot("41-closer", after: 1.5); pinch(2.6); shot("42-apart", after: 1.5)
        for _ in 0 ..< 3 { pinch(2.4) }                             // rows, with a heart under a finger
        pinch(0.5); pinch(0.5)
        XCTAssertFalse(has("暂停", "暫停", "Pause"), "a pinch plays nothing")
        press("一行放几首", "一行放幾首", "Songs per row"); press("一行放几首", "一行放幾首", "Songs per row"); press("一行放几首", "一行放幾首", "Songs per row"); Thread.sleep(forTimeInterval: 0.6)
        kind(); shot("43-kind", after: 2)
        XCTAssert(has("返回", "Back"), "opened a kind")
        for (i, y) in [0.72, 0.5].enumerated() {
            if i > 0, !has("返回", "Back") { kind(); Thread.sleep(forTimeInterval: 1.5) }
            at(0.005, y).press(forDuration: 0.05, thenDragTo: at(0.9, y)); shot("44-back\(i)", after: 1.2)
            XCTAssertFalse(has("返回", "Back"), "a swipe from the edge goes back at \(y)")
        }
        kind(); Thread.sleep(forTimeInterval: 1.5)
        at(0.8, 0.62).press(forDuration: 0.05, thenDragTo: at(0.2, 0.62)); Thread.sleep(forTimeInterval: 0.6)
        at(0.3, 0.62).press(forDuration: 0.05, thenDragTo: at(0.8, 0.62)); shot("45-shelf", after: 1.2)
        XCTAssert(has("返回", "Back"), "covers scroll back without leaving the page")
    }

    /// The pages behind a search, the lists asked for, the settings, and the door.
    @MainActor func testMore() {
        open(); continueAfterFailure = true
        Thread.sleep(forTimeInterval: 5); tab(2); shot("50-search", after: 1.5)
        let asked = app.buttons.allElementsBoundByIndex.first { $0.frame.minY > 170 && $0.frame.minY < 330 && $0.frame.width > 200 }
        asked?.tap(); shot("51-asked", after: 2)
        XCTAssert(has("返回", "Back"), "a list asked for opens")
        press("返回", "Back"); Thread.sleep(forTimeInterval: 1)
        app.textFields.firstMatch.tap(); app.typeText("dean\n"); Thread.sleep(forTimeInterval: 5)
        at(0.5, 0.6).press(forDuration: 0.05, thenDragTo: at(0.5, 0.36), withVelocity: .slow, thenHoldForDuration: 0.3); Thread.sleep(forTimeInterval: 0.6)
        app.buttons.matching(NSPredicate(format: "label == %@", "DEAN")).allElementsBoundByIndex.first { $0.frame.minY > 150 && $0.frame.maxY < 720 }?.tap(); shot("52-artist", after: 5)
        XCTAssert(has("返回", "Back"), "an artist opens")
        app.swipeUp(); app.swipeUp(); shot("53-artist-down", after: 1.5)
        shot("53-artist-end")
        let album = app.buttons.allElementsBoundByIndex.first { let f = $0.frame; return f.width > 120 && f.width < 170 && f.minX >= 0 && f.minY > 100 && f.maxY < 640 }
        if let album {
            print("WORDS album", album.label, album.frame, album.isHittable)
            album.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap(); shot("54-album", after: 5)
            XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label IN %@", ["相近的歌手", "相近的歌手", "Similar artists"])).allElementsBoundByIndex.contains { $0.isHittable }, "a finger on an album opens it")
        }
        press("返回", "Back"); Thread.sleep(forTimeInterval: 1); press("返回", "Back"); Thread.sleep(forTimeInterval: 1)
        tab(0); shot("55-before", after: 1); press("账号与播放", "帳戶與播放", "Account and playback"); shot("55-settings", after: 2)
        app.terminate()
        open(["-zy.out", "YES"], signedIn: false); shot("56-door", after: 3)
    }

    /// What waits below the screen can't be reached: every button there is, closed, once it has played, and closed again.
    @MainActor func testBelow() {
        open(); continueAfterFailure = true; Thread.sleep(forTimeInterval: 5)
        func below(_ when: String) {
            let low = app.buttons.matching(NSPredicate(format: "label IN %@", ["上一首", "Previous", "歌词", "歌詞", "Lyrics", "接下来", "接下來", "Up next"])).allElementsBoundByIndex.map { "\($0.label) \($0.frame)" }
            XCTAssert(low.isEmpty, "\(when): \(low)")
        }
        below("closed"); line.tap(); Thread.sleep(forTimeInterval: 1.5)
        at(0.5, 0.2).press(forDuration: 0.03, thenDragTo: at(0.5, 0.8)); Thread.sleep(forTimeInterval: 1.5); below("closed again")
        press("播放", "Play"); Thread.sleep(forTimeInterval: 9); line.tap(); Thread.sleep(forTimeInterval: 1.2); press("歌词", "歌詞", "Lyrics"); shot("90-words", after: 2)
        at(0.5, 0.15).press(forDuration: 0.03, thenDragTo: at(0.5, 0.8)); Thread.sleep(forTimeInterval: 1.2); below("closed on the words")
        line.tap(); shot("91-words", after: 0.35); shot("92-words", after: 1)
        XCTAssert(has("上一首", "Previous"), "opens again")
    }

    /// The site can't be reached: what was read before is still there, a page that wasn't says so, and pressing again answers.
    @MainActor func testOffline() {
        open(); Thread.sleep(forTimeInterval: 5); app.terminate()
        open(["-zy.origin", "http://localhost:9"]); shot("60-today", after: 2)
        XCTAssert(app.buttons.matching(NSPredicate(format: "label IN %@", ["今天", "Today"])).firstMatch.exists)
        tab(2); app.textFields.firstMatch.tap(); app.typeText("dean\n"); shot("61-search", after: 3)
        tab(0); at(0.4, 0.62).press(forDuration: 0.9); shot("62-menu", after: 1)
        let ways = app.buttons.allElementsBoundByIndex.filter { $0.isHittable && $0.frame.width > 180 && $0.frame.minX > 20 && $0.frame.maxY < app.frame.height * 0.7 }
        (ways.first { $0.label.hasPrefix("HeartBreakFast") } ?? ways[safe: 3])?.tap(); shot("63-page", after: 3)
        press("再试一次", "再試一次", "Try again"); shot("64-again", after: 0.1); shot("65-after", after: 2)
    }

    /// A song held down: next, a song that already waits further on, and not this one.
    @MainActor func testMenu() {
        open(); continueAfterFailure = true
        Thread.sleep(forTimeInterval: 5); app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "有一天")).firstMatch.tap(); Thread.sleep(forTimeInterval: 6)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "괜찮아도")).firstMatch
        row.press(forDuration: 1.2); shot("70-menu", after: 0.8)
        press("下一首放", "Play next"); shot("71-next", after: 1)
        XCTAssertEqual(app.state, .runningForeground, "a waiting song moves up")
        row.press(forDuration: 1.2); Thread.sleep(forTimeInterval: 0.8); press("不想听", "不想聽", "Not for me"); shot("72-not", after: 1)
        press("撤销", "復原", "撤銷", "Undo"); Thread.sleep(forTimeInterval: 1)
        line.tap(); Thread.sleep(forTimeInterval: 1.5); press("接下来", "接下來", "Up next"); shot("73-queue", after: 1.5)
        XCTAssert(has("暂停", "暫停", "Pause"), "goes on playing through all of it")
    }

    /// Closed in the middle of a song, it opens there again.
    @MainActor func testKeep() {
        open(); continueAfterFailure = true
        Thread.sleep(forTimeInterval: 5); press("播放", "Play"); Thread.sleep(forTimeInterval: 6)
        press("下一首", "Next"); Thread.sleep(forTimeInterval: 14); shot("60-before")
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1.5); app.terminate()
        open(); shot("61-again", after: 4)
        line.tap(); shot("62-open", after: 1.5)
        let place = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["进度", "進度", "Position"])).firstMatch.value as? String ?? ""
        print("WORDS place", place)
        XCTAssertFalse(place.isEmpty || place.hasPrefix("0:00"), "opens where it was left")
        press("播放", "Play"); shot("63-on", after: 7)
        let then = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["进度", "進度", "Position"])).firstMatch.value as? String ?? ""
        print("WORDS then", then)
        XCTAssert(has("暂停", "暫停", "Pause"), "and goes on")
    }

    /// Which buttons of a name there are, and which of them a finger would reach.
    /// A press makes a sound here. Nobody is asked first, and nobody is sent away: not a new listener, and not one who
    /// named YouTube Music when the first builds still asked.
    @MainActor func testHere() {
        continueAfterFailure = true
        for (n, before) in [[], ["-source", "music"]].enumerated() {
            open(before + ["-zy.alone", "9", "-fresh", "1"]); Thread.sleep(forTimeInterval: 4)
            press("播放", "Play"); Thread.sleep(forTimeInterval: 5)
            XCTAssertEqual(app.state, .runningForeground, "the app stays in front")
            XCTAssert(has("暂停", "暫停", "Pause"), "it plays here at the first press")
            shot("60-here-\(n)")
            app.terminate()
        }
        open(["-plays", "youtube", "-zy.alone", "9"]); Thread.sleep(forTimeInterval: 4)
        press("播放", "Play"); Thread.sleep(forTimeInterval: 4); line.tap(); shot("61-open", after: 2)
        XCTAssert(has("暂停", "暫停", "Pause"), "the card opens the player, and the song goes on")
        XCTAssert(app.buttons.matching(NSPredicate(format: "label IN %@", ["去 YouTube Music 接着听", "到 YouTube Music 接著聽", "Continue in YouTube Music"])).firstMatch.exists, "the way out says where it goes")
        shot("62-alone", after: 12)
        XCTAssertFalse(has("下一首", "Next"), "left alone, the song has the screen")
        at(0.5, 0.85).tap(); shot("63-back", after: 1)
        XCTAssert(has("下一首", "Next"), "a touch brings it back"); XCTAssert(has("暂停", "暫停", "Pause"), "and presses nothing")
        press("更多", "More"); Thread.sleep(forTimeInterval: 1); press("用什么放歌", "用甚麼放歌", "Play songs with"); shot("64-ways", after: 1.5)
        let other = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "YouTube Music App")).firstMatch
        other.tap(); Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(app.state, .runningForeground, "choosing the other app opens nothing"); shot("65-other")
        XCTAssert(has("在 YouTube Music 里放", "在 YouTube Music 播放", "Play in YouTube Music") && !has("下一首", "Next"), "one thing to press, and it says where it leads")
        press("改在知音里放", "改在知音裡放", "Play in Zhiyin instead"); shot("66-here-again", after: 5)
        XCTAssert(has("暂停", "暫停", "Pause"), "one press and it plays here again")
    }

    /// The song goes with them through every page, and is still there when they come back from somewhere else.
    @MainActor func testAway() {
        open(["-told.away", "0"]); continueAfterFailure = true; Thread.sleep(forTimeInterval: 4)
        press("播放", "Play"); Thread.sleep(forTimeInterval: 5); shot("73-today")
        at(0.5, 0.5).press(forDuration: 0.03, thenDragTo: at(0.5, 0.12), withVelocity: 900, thenHoldForDuration: 0); shot("74-down", after: 1)
        at(0.8, 0.78).press(forDuration: 0.03, thenDragTo: at(0.8, 0.3), withVelocity: 900, thenHoldForDuration: 0); Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(has("上一首", "Previous"), "a thumb that scrolls from the card opens nothing")
        tab(1); shot("75-music", after: 1.2)
        XCTAssert(has("播放", "Play"), "another page's button plays that page"); kind(); shot("76-kind", after: 1.2)
        tab(2); app.textFields.firstMatch.tap(); app.typeText("dean"); shot("77-typing", after: 2)
        XCTAssert(has("暂停", "暫停", "Pause") || !app.buttons.matching(NSPredicate(format: "label IN %@", ["播放", "Play"])).firstMatch.isHittable, "typing stops nothing")
        app.typeText("\n"); shot("78-found", after: 2)
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "What 2 Do")).firstMatch.tap(); Thread.sleep(forTimeInterval: 5)
        line.tap(); Thread.sleep(forTimeInterval: 1.5); press("接下来", "接下來", "Up next"); shot("78-next", after: 1.5); press("接下来", "接下來", "Up next")
        at(0.5, 0.2).press(forDuration: 0.03, thenDragTo: at(0.5, 0.8)); Thread.sleep(forTimeInterval: 1.2)
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 9); app.activate(); shot("79-back", after: 1.6)
        XCTAssert(has("去 YouTube Music", "到 YouTube Music", "YouTube Music"), "the way to go on with the phone locked is there, once or twice")
        Thread.sleep(forTimeInterval: 2); XCTAssert(has("暂停", "暫停", "Pause"), "it plays again by itself")
    }

    /// YouTube's window keeps its own tap, also before the song has come: it stops, and what the dock says is so.
    @MainActor func testWindow() {
        open(); continueAfterFailure = true; Thread.sleep(forTimeInterval: 4)
        func window() -> XCUICoordinate { let t = app.buttons.matching(NSPredicate(format: "label IN %@", ["今天", "Today"])).firstMatch.frame; return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 110, dy: t.minY - 110)) }
        for (i, wait) in [6, 0.7, 0.3].enumerated() {
            if i == 0 { press("播放", "Play") } else { press("下一首", "Next"); if !has("暂停", "暫停", "Pause") { press("播放", "Play") } }
            Thread.sleep(forTimeInterval: wait); window().tap(); Thread.sleep(forTimeInterval: 5); shot("98-window-\(i)", after: 0)
            let on = has("暂停", "暫停", "Pause"), a = app.screenshot().pngRepresentation; Thread.sleep(forTimeInterval: 1.5)
            if on { XCTAssertNotEqual(a, app.screenshot().pngRepresentation, "it says it plays, so something moves") } else { print("WORDS window", i, "stopped") }
            press("播放", "Play"); Thread.sleep(forTimeInterval: 4)
        }
    }

    /// Back from YouTube Music the list is offered from where it has got to; in the morning, today's list waits.
    @MainActor func testBack() {
        open(["-handed", env["HANDED"] ?? ""]); continueAfterFailure = true; shot("95-offer", after: 4)
        press("从这首接着", "從這首接著", "Go on here"); shot("96-on", after: 5)
        XCTAssert(has("暂停", "暫停", "Pause"), "it goes on here, from there")
        app.terminate(); open(); shot("97-again", after: 4)
    }

    /// How long a press takes to sound: the engine's log has the times.
    @MainActor func testStarts() {
        open(); Thread.sleep(forTimeInterval: 4); press("播放", "Play"); Thread.sleep(forTimeInterval: 7)
        for _ in 0 ..< 6 { press("下一首", "Next"); Thread.sleep(forTimeInterval: 5) }
    }

    @MainActor func testWhich() {
        open(); Thread.sleep(forTimeInterval: 4); press("播放", "Play"); Thread.sleep(forTimeInterval: 6); line.tap(); Thread.sleep(forTimeInterval: 2)
        for b in app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["暂停", "播放", "Pause", "Play"])).allElementsBoundByIndex { print("WORDS", b.elementType.rawValue, b.label, b.frame, b.isHittable) }
        press("暂停", "暫停", "Pause"); Thread.sleep(forTimeInterval: 1.5)
        for b in app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["暂停", "播放", "Pause", "Play"])).allElementsBoundByIndex { print("WORDS then", b.elementType.rawValue, b.label, b.frame, b.isHittable) }
        shot("35-which")
    }

    @MainActor func testWords() {
        open(); Thread.sleep(forTimeInterval: 4)
        press("播放", "Play"); Thread.sleep(forTimeInterval: 5)
        line.tap(); Thread.sleep(forTimeInterval: 2)
        let q = app.buttons.matching(NSPredicate(format: "label IN %@", ["歌词", "歌詞", "Lyrics"]))
        for b in q.allElementsBoundByIndex { print("WORDS", b.label, b.frame, b.isHittable) }
        q.firstMatch.tap(); shot("30-words", after: 3)
        for b in q.allElementsBoundByIndex { print("WORDS2", b.label, b.frame, b.isSelected) }
        shot("31-words", after: 12)
    }

    @MainActor func testPlayer() {
        open(); continueAfterFailure = true
        Thread.sleep(forTimeInterval: 5)
        press("播放", "Play"); shot("20-playing", after: 7)
        XCTAssert(has("暂停", "暫停", "Pause"), "plays")
        line.tap(); shot("21-now", after: 2.5)
        XCTAssert(has("歌词", "歌詞", "Lyrics"), "opens")
        XCTAssert(has("暂停", "暫停", "Pause"), "goes on playing while it opens")
        press("歌词", "歌詞", "Lyrics"); shot("22-words", after: 3)
        press("接下来", "接下來", "Up next"); shot("23-queue", after: 1.5)
        press("接下来", "接下來", "Up next"); Thread.sleep(forTimeInterval: 1)
        at(0.8, 0.35).press(forDuration: 0.03, thenDragTo: at(0.15, 0.35)); shot("24-swiped", after: 6)
        XCTAssert(has("暂停", "暫停", "Pause"), "the next song plays")
        press("暂停", "暫停", "Pause"); shot("25-paused", after: 1)
        XCTAssert(has("播放", "Play"), "pauses")
        at(0.5, 0.2).press(forDuration: 0.03, thenDragTo: at(0.5, 0.8)); shot("26-closed", after: 1.2)
        XCTAssertFalse(has("歌词", "歌詞", "Lyrics"), "goes away downwards")
    }

    /// One sitting, the way a hand does it, for a recording: looked at frame by frame afterwards.
    @MainActor func testFeel() {
        open(); continueAfterFailure = true
        let t0 = Date.now
        func say(_ w: String) { print("FEEL", String(format: "%.2f", Date.now.timeIntervalSince(t0)), w) }
        Thread.sleep(forTimeInterval: 4); say("play"); press("播放", "Play"); Thread.sleep(forTimeInterval: 7)
        say("scroll"); app.swipeUp(velocity: .slow); Thread.sleep(forTimeInterval: 1); app.swipeUp(); Thread.sleep(forTimeInterval: 1.2)
        say("open"); line.tap(); Thread.sleep(forTimeInterval: 1.6)
        say("close by finger"); at(0.5, 0.2).press(forDuration: 0.03, thenDragTo: at(0.5, 0.75), withVelocity: 900, thenHoldForDuration: 0); Thread.sleep(forTimeInterval: 1.2)
        say("open by finger"); line.press(forDuration: 0.05, thenDragTo: at(0.3, 0.3), withVelocity: 500, thenHoldForDuration: 0.4); Thread.sleep(forTimeInterval: 1.2)
        say("half pull"); at(0.5, 0.25).press(forDuration: 0.05, thenDragTo: at(0.5, 0.42), withVelocity: .slow, thenHoldForDuration: 0.3); Thread.sleep(forTimeInterval: 0.8)
        say("swipe song"); at(0.85, 0.35).press(forDuration: 0.03, thenDragTo: at(0.2, 0.35), withVelocity: 700, thenHoldForDuration: 0); Thread.sleep(forTimeInterval: 5)
        say("words"); press("歌词", "歌詞", "Lyrics"); Thread.sleep(forTimeInterval: 4)
        say("queue"); press("接下来", "接下來", "Up next"); Thread.sleep(forTimeInterval: 1.6)
        say("sleeve"); press("接下来", "接下來", "Up next"); Thread.sleep(forTimeInterval: 1)
        say("pause"); for b in app.buttons.matching(NSPredicate(format: "label == %@", "暂停")).allElementsBoundByIndex { print("WORDS pause", b.frame, b.isHittable) }; press("暂停", "暫停", "Pause"); Thread.sleep(forTimeInterval: 1)
        say("close"); at(0.5, 0.2).press(forDuration: 0.03, thenDragTo: at(0.5, 0.75), withVelocity: 900, thenHoldForDuration: 0); Thread.sleep(forTimeInterval: 1.2)
        say("end")
    }

    /// The pages: a picture grows into its page and back, a line pushed aside, the songs closer together.
    @MainActor func testTurn() {
        open(); continueAfterFailure = true
        let t0 = Date.now
        func say(_ w: String) { print("FEEL", String(format: "%.2f", Date.now.timeIntervalSince(t0)), w) }
        Thread.sleep(forTimeInterval: 4)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "나의")).firstMatch
        say("push right"); let r = row.frame.midY / app.frame.height; at(0.3, r).press(forDuration: 0.03, thenDragTo: at(0.75, r), withVelocity: 500, thenHoldForDuration: 0.2); shot("80-next", after: 0.8)
        if app.frame.height < 700 { at(0.5, 0.55).press(forDuration: 0.03, thenDragTo: at(0.5, 0.25), withVelocity: 300, thenHoldForDuration: 0.2); Thread.sleep(forTimeInterval: 1) }      // a small phone: the next line is under the dock
        say("push left"); let f = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "괜찮아도")).firstMatch.frame.midY / app.frame.height; at(0.7, f).press(forDuration: 0.03, thenDragTo: at(0.1, f), withVelocity: 500, thenHoldForDuration: 0.2); shot("81-away", after: 1)
        press("撤销", "復原", "Undo"); Thread.sleep(forTimeInterval: 1)
        say("music"); tab(1); shot("82-music", after: 1.2); say("kind"); kind(); shot("83-kind", after: 1.4)
        say("back"); at(0.0, 0.5).press(forDuration: 0.05, thenDragTo: at(0.9, 0.5), withVelocity: 700, thenHoldForDuration: 0); shot("84-back", after: 1)
        say("density"); app.swipeUp(); Thread.sleep(forTimeInterval: 1); for by in [0.5, 0.5, 2.1, 2.1] as [CGFloat] { pinch(by); Thread.sleep(forTimeInterval: 0.9) }; app.swipeUp(); app.swipeUp(); Thread.sleep(forTimeInterval: 1)
        let years = app.otherElements.matching(NSPredicate(format: "label IN %@", ["年份", "Years", "Year"])).firstMatch, box = years.frame
        XCTAssert(years.exists, "the years stand at the side")
        func year(_ i: Int) -> XCUICoordinate { at(box.midX / app.frame.width, (box.minY + 27 * (CGFloat(i) + 0.5)) / app.frame.height) }
        say("years"); year(0).press(forDuration: 0.3, thenDragTo: year(5), withVelocity: 60, thenHoldForDuration: 0.4); shot("85-years", after: 0.3)
        XCTAssertEqual(years.value as? String, String((Calendar.current.component(.year, from: .now)) - 5), "the page is at the year under the finger")
        year(5).press(forDuration: 0.1, thenDragTo: year(1), withVelocity: 400, thenHoldForDuration: 0.1); Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(years.value as? String, String((Calendar.current.component(.year, from: .now)) - 1), "and back")
        say("account"); tab(0); at(0.5, 0.3).press(forDuration: 0.03, thenDragTo: at(0.5, 0.9), withVelocity: 2000, thenHoldForDuration: 0); Thread.sleep(forTimeInterval: 1)
        press("账号与播放", "帳戶與播放", "Account and playback"); shot("86-account", after: 1.5)
        app.terminate()
        say("end")
    }
}

private extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }
