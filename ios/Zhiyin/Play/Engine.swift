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
    func look()                 // catch up with what happened since
}
extension Engine { func look() {} }

enum Event: Equatable {
    case playing, paused
    case ended(past: [String] = [])             // the queue it was given is over; past: songs it went through since we last looked
    case moved(String, past: [String])          // on to this song by itself, over these
    case failed(Int)            // YouTube's code; -1 it wasn't reached, -2 Apple's catalogue wasn't, -3 Apple Music won't play for them
    case missing                // not in this catalogue
}

enum Source: String, CaseIterable, Identifiable {
    case apple, youtube
    var id: String { rawValue }
}
