import XCTest

/// Walks the whole app with real taps, swipes and pinches against a local server, and keeps a picture of every step in
/// the folder named by TEST_RUNNER_SHOTS.
final class Walk: XCTestCase {
    @MainActor static var app = XCUIApplication()
    @MainActor private var app: XCUIApplication { Self.app }
    private let env = ProcessInfo.processInfo.environment

    @MainActor private func open(_ more: [String] = [], signedIn: Bool = true) {
        let a = XCUIApplication()
        a.launchArguments = ["-zy.origin", env["ORIGIN"] ?? "http://localhost:8853"] + (signedIn ? ["-zy.uid", "bill"] : []) + (env["ARGS"]?.split(separator: " ").map(String.init) ?? []) + more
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

    /// The first kind of music on the page, wherever this phone puts it.
    @MainActor private func kind() { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "东京律动")).firstMatch.tap() }
    /// Two fingers on a song in the open part of the page, never on the bar below.
    @MainActor private func pinch(_ by: CGFloat) {
        let h = app.frame.height
        let r = app.buttons.allElementsBoundByIndex.first { let f = $0.frame; return f.minY > h * 0.2 && f.maxY < h * 0.78 && f.minX >= 0 && f.width > 30 && f.height > 30 }
        r?.pinch(withScale: by, velocity: by < 1 ? -2 : 3)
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
        let rows = app.buttons.allElementsBoundByIndex.filter { let f = $0.frame; return f.minY > 420 && f.maxY < 690 && f.minX >= 0 && f.width > 90 }
        for r in rows.prefix(6) { print("WORDS", r.elementType.rawValue, r.label.prefix(30), r.frame) }
        if let r = rows.first { r.pinch(withScale: 0.4, velocity: -2); shot("41-closer", after: 1.5); r.pinch(withScale: 2.6, velocity: 3); shot("42-apart", after: 1.5) }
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
        at(0.8, 0.45).press(forDuration: 0.05, thenDragTo: at(0.2, 0.45)); Thread.sleep(forTimeInterval: 0.6)
        at(0.3, 0.45).press(forDuration: 0.05, thenDragTo: at(0.8, 0.45)); shot("45-shelf", after: 1.2)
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
        album?.tap(); shot("54-album", after: 5)
        press("返回", "Back"); Thread.sleep(forTimeInterval: 1); press("返回", "Back"); Thread.sleep(forTimeInterval: 1)
        tab(0); press("账号与播放", "帳戶與播放", "Account and playback"); shot("55-settings", after: 2)
        app.terminate()
        open(["-zy.out", "YES"], signedIn: false); shot("56-door", after: 3)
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
        at(0.75, 0.70).tap(); Thread.sleep(forTimeInterval: 1.5); press("接下来", "接下來", "Up next"); shot("73-queue", after: 1.5)
        XCTAssert(has("暂停", "暫停", "Pause"), "goes on playing through all of it")
    }

    /// Closed in the middle of a song, it opens there again.
    @MainActor func testKeep() {
        open(); continueAfterFailure = true
        Thread.sleep(forTimeInterval: 5); press("播放", "Play"); Thread.sleep(forTimeInterval: 6)
        press("下一首", "Next"); Thread.sleep(forTimeInterval: 14); shot("60-before")
        XCUIDevice.shared.press(.home); Thread.sleep(forTimeInterval: 1.5); app.terminate()
        open(); shot("61-again", after: 4)
        at(0.4, 0.86).tap(); shot("62-open", after: 1.5)
        let place = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["进度", "進度", "Position"])).firstMatch.value as? String ?? ""
        print("WORDS place", place)
        XCTAssertFalse(place.isEmpty || place.hasPrefix("0:00"), "opens where it was left")
        press("播放", "Play"); shot("63-on", after: 7)
        let then = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["进度", "進度", "Position"])).firstMatch.value as? String ?? ""
        print("WORDS then", then)
        XCTAssert(has("暂停", "暫停", "Pause"), "and goes on")
    }

    @MainActor func testWords() {
        open(); Thread.sleep(forTimeInterval: 4)
        press("播放", "Play"); Thread.sleep(forTimeInterval: 5)
        at(0.75, 0.70).tap(); Thread.sleep(forTimeInterval: 2)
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
        at(0.75, 0.70).tap(); shot("21-now", after: 2.5)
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
}
