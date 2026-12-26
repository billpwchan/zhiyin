import Foundation

/// Something that can play a song. The player keeps the queue; an engine that goes on by itself with the screen off is
/// also told what comes next, and says when it moved.
protocol Engine: AnyObject {
    var tell: ((Event) -> Void)? { get set }
    var time: Double { get }
    var length: Double { get }
    func start(_ s: Song, at: Double, next: [Song], play: Bool)
    func follow(_ next: [Song])
    func play()
    func pause()
    func seek(_ t: Double)
    func stop()
}

enum Event: Equatable {
    case playing, paused, ended
    case moved(String)          // on to this song of the queue by itself
    case failed(Int)            // YouTube's code; -1 it wasn't reached, -2 Apple's catalogue wasn't, -3 Apple Music won't play for them
    case missing                // not in this catalogue
}

enum Source: String, CaseIterable, Identifiable {
    case apple, youtube
    var id: String { rawValue }
}
