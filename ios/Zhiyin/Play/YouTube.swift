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
    private var tries = 0
    let view: WKWebView

    override init() {
        let c = WKWebViewConfiguration()
        c.allowsInlineMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = []
        c.allowsPictureInPictureMediaPlayback = false
        view = WKWebView(frame: CGRect(x: 0, y: 0, width: 300, height: 300), configuration: c)
        super.init()
        c.userContentController.add(Relay(self), name: "zy")
        view.navigationDelegate = self
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.isScrollEnabled = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.accessibilityLabel = String(localized: "YouTube 播放窗口")
    }

    private func open() {
        guard !opening else { return }
        opening = true
        // YouTube wants to know which app embeds it: the bundle id as an address
        view.loadHTMLString(Self.page, baseURL: URL(string: "https://art.billpwchan.zhiyin"))
        tries += 1
        let n = tries
        Task {                                  // blocked half-way, the page says nothing at all
            try? await Task.sleep(for: .seconds(14))
            guard n == tries, opening else { return }
            let play = want?.play == true
            lost()
            if play { tell?(.failed(-1)) }
        }
    }

    func start(_ s: Song, at: Double, next: [Song], play: Bool) {
        time = at; length = s.d; held = s.v
        guard up else { want = (s.v, play, at); return open() }
        put(s.v, play, at)
    }
    private func put(_ v: String, _ play: Bool, _ at: Double) { run("\(play ? "yt.loadVideoById" : "yt.cueVideoById")('\(v)',\(Int(at)))") }
    func follow(_ next: [Song]) {}
    func play() { up ? run("yt.playVideo()") : open(); if !up { want?.play = true } }
    func pause() { want?.play = false; run("yt.pauseVideo()") }
    func seek(_ t: Double) { time = t; want?.at = t; run("yt.seekTo(\(t),true)") }
    func stop() { want = nil; run("yt.stopVideo()") }
    private func run(_ js: String) { if up { view.evaluateJavaScript(js + ";0") } }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let b = m.body as? [String: Any], let k = b["k"] as? String else { return }
        let n = (b["n"] as? NSNumber)?.doubleValue ?? 0
        switch k {
        case "ready":
            up = true; opening = false
            if let w = want { want = nil; put(w.v, w.play, w.at) }
        case "time":
            guard want == nil else { return }
            time = n
            if let d = (b["d"] as? NSNumber)?.doubleValue, d > 0 { length = d }
        case "state":
            switch Int(n) { case 1: tell?(.playing); case 2: tell?(.paused); case 0: tell?(.ended()); default: break }
        case "error":
            if n < 0 { lost() }
            tell?(.failed(Int(n)))
        default: break
        }
    }

    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard a.navigationType == .linkActivated, let u = a.request.url else { return .allow }
        await UIApplication.shared.open(u)   // "Watch on YouTube" goes to YouTube
        return .cancel
    }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { lost(); tell?(.failed(-1)) }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { lost(); tell?(.paused) }
    /// The page is gone, or never came: the next press opens it again at the same song and place.
    private func lost() {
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
    const tick=()=>{if(yt&&yt.getCurrentTime)say('time',yt.getCurrentTime(),yt.getDuration())};setInterval(tick,250);
    const s=document.createElement('script');s.src='https://www.youtube.com/iframe_api';s.onerror=()=>say('error',-1);document.head.append(s)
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
