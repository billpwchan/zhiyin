import AppIntents
import SwiftUI

@main
struct ZhiyinApp: App {
    var body: some Scene {
        WindowGroup { RootView().preferredColorScheme(.dark).tint(Color.amber) }
    }
}

/// "播放今天的歌单" for Siri, Spotlight, Shortcuts and the Action button.
struct PlayToday: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "播放今天的歌单"
    static let description = IntentDescription("从头播放知音今天排好的歌")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        await Shelf.shared.open()
        Player.shared.playToday(Shelf.shared.today)
        return .result()
    }
}

struct Shortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayToday(), phrases: ["用\(.applicationName)播放今天的歌单", "Play today's songs in \(.applicationName)"], shortTitle: "今天的歌单", systemImageName: "play.fill")
    }
}
