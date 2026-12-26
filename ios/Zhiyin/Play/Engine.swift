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
    func loop(_ on: Bool)       // the same song again
}
extension Engine { func look() {}; func loop(_ on: Bool) {} }

enum Event: Equatable {
    case playing, paused
    case ended(past: [String] = [])             // the queue it was given is over; past: songs it went through since we last looked
    case moved(String, past: [String])          // on to this song by itself, over these
    case failed(Int)            // YouTube's code; -1 it wasn't reached, -2 Apple's catalogue wasn't, -3 Apple Music won't play for them
    case missing                // not in this catalogue
}

enum Source: String, CaseIterable, Identifiable {
    case apple, youtube
    case music                  // YouTube Music's own app: this one makes the list, that one plays it, also with the screen locked
    var id: String { rawValue }
    var name: String { self == .apple ? "Apple Music" : self == .music ? "YouTube Music" : "YouTube" }
}

/// A list handed to YouTube Music: YouTube makes a passing list of any songs named in a link, and its music app opens it.
enum Handing {
    static func link(_ songs: [Song], at t: Double = 0, daily: String? = nil) async -> URL {
        let first = songs[0].v, tail = t > 15 ? "&t=\(Int(t))s" : ""
        let plain = URL(string: "https://www.youtube.com/watch_videos?video_ids=" + songs.prefix(50).map(\.v).joined(separator: ","))!
        var list = daily
        if list == nil {
            var r = URLRequest(url: plain); r.timeoutInterval = 4; r.httpMethod = "HEAD"
            let s = URLSession(configuration: .ephemeral, delegate: Still(), delegateQueue: nil)
            defer { s.finishTasksAndInvalidate() }
            if let (_, a) = try? await s.data(for: r), let to = (a as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location") {
                list = URLComponents(string: to)?.queryItems?.first { $0.name == "list" }?.value
            }
        }
        guard let list else { return plain }                    // the YouTube app opens this one, and plays on as well
        return URL(string: "https://music.youtube.com/watch?v=\(first)&list=\(list)\(tail)") ?? plain
    }
    private nonisolated final class Still: NSObject, URLSessionTaskDelegate {      // where the link leads is all that is wanted
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection a: HTTPURLResponse, newRequest r: URLRequest, completionHandler go: @escaping @Sendable (URLRequest?) -> Void) { go(nil) }
    }
}
