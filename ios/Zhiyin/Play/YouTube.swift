import os
import SwiftUI
import WebKit

/// YouTube's own player in the page's place for it. It stays in sight while it plays and stops with the app, which is
/// what YouTube asks of any player that isn't its own.
final class YouTube: NSObject, Engine, WKScriptMessageHandler, WKNavigationDelegate {
    var tell: ((Event) -> Void)?
    private(set) var time = 0.0
    private(set) var length = 0.0
    private var up = false, opening = false, want: (v: String, play: Bool, at: Double)?
    private var held = ""                   // the song in the player
    private var tries = 0, again = 0
    private var puts = 0, spoke = false     // the player has answered to the last song it was given
    private var begun = false               // and its clock is that song's
    private var on = false                  // it should be sounding
    private var changing = false            // on its way to another song: YouTube says "paused" for the one it leaves
    private var fell = 0                    // times the page went down since it last played
    private var came = false                // the new song has shown itself: a "paused" from here on is a finger on the window
    private var dry = 0                     // times it had to be woken since it last went on for a while
    private var dryAt = 0.0
    #if DEBUG
    private static let log = Logger(subsystem: "art.billpwchan.zhiyin", category: "youtube")
    #endif
    private(set) var view = WKWebView()

    override init() { super.init(); view = make() }
    private func make() -> WKWebView {
        let c = WKWebViewConfiguration()
        c.allowsInlineMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = []
        c.allowsPictureInPictureMediaPlayback = false
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 300, height: 300), configuration: c)
        c.userContentController.add(Relay(self), name: "zy")
        view.navigationDelegate = self
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.isScrollEnabled = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.accessibilityLabel = String(localized: "YouTube 播放窗口")
        return view
    }
    /// Now and then WebKit's player hangs: with nothing loaded, and then every song given to it hangs as well; or with the song
    /// there, and it just doesn't go on. It is pushed, asked again, and at last given a new
    /// page and the song from its start: from there it has never been seen to hang.
    private func parched(_ has: Bool) {
        guard on else { return }
        dry += 1; dryAt = time
        let ways = has ? ["push", "ask", "page"] : ["ask", "page"], way = dry <= ways.count ? ways[dry - 1] : nil
        #if DEBUG
        Self.log.notice("dry \(self.dry) \(way ?? "end", privacy: .public) at \(self.time)")
        #endif
        switch way {
        case "push": run("yt.seekTo(\(time),true);yt.playVideo()")
        case "ask": put(held, true, time)
        case "page":
            let old = view
            view = make(); view.frame = old.frame; view.autoresizingMask = old.autoresizingMask
            old.navigationDelegate = nil; old.stopLoading()
            old.superview?.addSubview(view); old.removeFromSuperview()
            time = 0; dryAt = 0; lost(); want?.play = true; open()
        default: dry = 0; lost(); on = false; tell?(.failed(-1))
        }
    }

    private func open() {
        guard !opening else { return }
        opening = true
        // YouTube wants to know which app embeds it: the bundle id as an address
        view.loadHTMLString(Self.page, baseURL: URL(string: "https://art.billpwchan.zhiyin"))
        tries += 1
        let n = tries
        Task {                                  // blocked half-way, the page says nothing at all
            try? await Task.sleep(for: .seconds(8 + again * 3))
            guard n == tries, opening else { return }
            if again < 2 { again += 1; opening = false; return open() }      // what hangs is asked for again: it mostly comes at once then
            again = 0
            let play = want?.play == true
            lost()
            if play { tell?(.failed(-1)) }
        }
    }

    func start(_ s: Song, at: Double, next: [Song], play: Bool) {
        time = at; length = s.d; held = s.v; on = play; dry = 0
        guard up else { want = (s.v, play, at); return open() }
        put(s.v, play, at)
    }
    func warm(_ s: Song, at: Double) {
        guard !up, !opening else { return }
        time = at; length = s.d; held = s.v; want = (s.v, false, at)
        open()
    }
    private func put(_ v: String, _ play: Bool, _ at: Double) {
        changing = play; begun = false; spoke = false; came = false; puts += 1
        ask(v, play, at, puts, .now)
    }
    /// WebKit plays nothing in a page that has no window yet, and a song asked for too early may hang there for good.
    private func ask(_ v: String, _ play: Bool, _ at: Double, _ n: Int, _ since: Date) {
        guard n == puts, up else { return }
        if play, view.window == nil, Date.now.timeIntervalSince(since) < 3 {
            Task { try? await Task.sleep(for: .milliseconds(16)); ask(v, play, at, n, since) }
            return
        }
        run("\(play ? "yt.loadVideoById" : "yt.cueVideoById")('\(v)',\(Int(at)))")
        let s = held
        if play { Task { try? await Task.sleep(for: .seconds(4)); if changing, held == s, n == puts { await settle() } } }
        if play { Task { try? await Task.sleep(for: .seconds(6)); if n == puts, !spoke, on, up { lost(); want?.play = true; open() } } }      // not a word: the page is gone
    }
    /// On its way for long enough: a "paused" that came meanwhile was passed over, and may have been a finger on the window.
    private func settle() async {
        let is2 = (try? await view.evaluateJavaScript("yt.getPlayerState()") as? Int) == 2
        guard changing else { return }
        changing = false
        if is2, on { on = false; tell?(.paused) }
    }
    func follow(_ next: [Song]) {}
    func play() { on = true; up ? run("yt.playVideo()") : open(); if !up { want?.play = true } }
    func pause() { on = false; changing = false; want?.play = false; run("yt.pauseVideo()") }
    func seek(_ t: Double) { time = t; want?.at = t; run("yt.seekTo(\(t),true)") }
    func stop() { on = false; want = nil; run("yt.stopVideo()") }
    private func run(_ js: String) { if up { view.evaluateJavaScript(js + ";0") } }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard m.webView === view, let b = m.body as? [String: Any], let k = b["k"] as? String else { return }      // a page that was replaced has nothing more to say
        let n = (b["n"] as? NSNumber)?.doubleValue ?? 0
        #if DEBUG
        if k != "time" { Self.log.notice("\(k, privacy: .public) \(n)") }
        #endif
        switch k {
        case "ready":
            up = true; opening = false; again = 0
            if let w = want { want = nil; put(w.v, w.play, w.at) }
        case "time":
            guard want == nil, begun else { return }
            time = n; if dry > 0, n > dryAt + 6 { dry = 0 }
            if let d = (b["d"] as? NSNumber)?.doubleValue, d > 0 { length = d }
        case "state":
            spoke = true; if n == 1 || n == 2 { begun = true }; if n == -1 || n == 3 { came = true }
            switch Int(n) {
            case 1: on = true; changing = false; fell = 0; tell?(.playing)
            case 2:
                if !changing || came { changing = false; on = false; tell?(.paused) }
            case 0: tell?(.ended())
            default: break
            }
        case "dry": parched(n > 0)
        case "error":
            let asked = on || want?.play == true
            if n < 0 { lost() }
            if asked { tell?(.failed(Int(n))) }      // fetched ahead of time, it fails without a word
        default: break
        }
    }

    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard a.navigationType == .linkActivated, let u = a.request.url else { return .allow }
        await UIApplication.shared.open(u)   // "Watch on YouTube" goes to YouTube
        return .cancel
    }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        #if DEBUG
        Self.log.notice("nav \(e.localizedDescription, privacy: .public)")
        #endif
        let asked = on || want?.play == true
        lost(); if asked { tell?(.failed(-1)) }
    }
    /// iOS takes a page's process away when memory is short, now and then at its very start: open it again and go on.
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) {
        lost()
        guard fell < 3, UIApplication.shared.applicationState == .active else { on = false; tell?(.paused); return }
        fell += 1
        want?.play = on
        open()
    }
    /// The page is gone, or never came: the next press opens it again at the same song and place.
    private func lost() {
        #if DEBUG
        Self.log.notice("lost")
        #endif
        up = false; opening = false
        if !held.isEmpty { want = (held, false, time) }
    }

    private final class Relay: NSObject, WKScriptMessageHandler {   // the web view keeps its handlers alive
        weak var to: YouTube?
        init(_ y: YouTube) { to = y }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { to?.userContentController(c, didReceive: m) }
    }

    private static let page = """
    <!doctype html><meta name=viewport content="width=device-width,initial-scale=1"><style>html,body,#yt{margin:0;width:100%;height:100%;background:#000;overflow:hidden}</style><div id=yt></div>
    <script>
    const say=(k,n,d)=>webkit.messageHandlers.zy.postMessage({k,n,d});let yt;
    function onYouTubeIframeAPIReady(){yt=new YT.Player('yt',{width:'100%',height:'100%',playerVars:{playsinline:1,controls:0,fs:0,rel:0,iv_load_policy:3,disablekb:1,origin:'https://art.billpwchan.zhiyin',widget_referrer:'https://art.billpwchan.zhiyin'},
    events:{onReady(){say('ready')},onStateChange(e){say('state',e.data);tick()},onError(e){say('error',e.data)}}})}
    const tick=()=>{if(yt&&yt.getCurrentTime)say('time',yt.getCurrentTime(),yt.getDuration())};
    let dry=0,far=12,last=-1,well=0;setInterval(()=>{const s=yt&&yt.getPlayerState?yt.getPlayerState():-1;if(s==1||s==3)tick();if(s!=1&&s!=3){dry=0;return}
    const t=yt.getCurrentTime();if(t!=last){well++;dry=0}else if(s==3){well=0;dry++}last=t;if(well>24)far=12;
    if(dry>=far){const has=yt.getVideoLoadedFraction()*yt.getDuration()>t+2;dry=0;far=has?12:24;say('dry',has?1:0)}},250);
    let n=0;const get=()=>{const s=document.createElement('script');s.src='https://www.youtube.com/iframe_api';s.onerror=()=>++n<4?setTimeout(get,700*n):say('error',-1);document.head.append(s)};get()
    </script>
    """
}

struct Hosted: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { let box = UIView(); box.clipsToBounds = true; fill(box); return box }
    func updateUIView(_ box: UIView, context: Context) { fill(box) }
    private func fill(_ box: UIView) {
        guard view.superview !== box else { return }
        view.frame = box.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        box.addSubview(view)
    }
}
