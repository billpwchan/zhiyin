import CoreImage.CIFilterBuiltins
import ImageIO
import SwiftUI

/// Sleeves: loaded at the size they are shown, kept in memory and on disk.
final class Covers {
    static let shared = Covers()
    private let memory = NSCache<NSString, UIImage>()
    private var asked: [String: Task<UIImage?, Never>] = [:]
    private let net: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: 8 << 20, diskCapacity: 400 << 20)
        c.requestCachePolicy = .returnCacheDataElseLoad
        c.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: c)
    }()
    init() { memory.totalCostLimit = 160 << 20 }

    nonisolated static func address(_ template: String, _ px: Int) -> URL? {
        let size = px <= 160 ? 160 : px <= 320 ? 320 : px <= 640 ? 640 : 1200
        return URL(string: template.replacing("{s}", with: String(size)).replacing(/=w\d+-h\d+/, with: "=w\(size)-h\(size)"))
    }

    func ready(_ template: String, _ px: Int) -> UIImage? { memory.object(forKey: "\(template)#\(px)" as NSString) }
    /// The same sleeve at whatever size it was last shown: it stands in while the size asked for is on its way.
    func anySize(_ template: String) -> UIImage? { memory.object(forKey: template as NSString) }

    func image(_ template: String, _ px: Int) async -> UIImage? {
        let key = "\(template)#\(px)"
        if let i = memory.object(forKey: key as NSString) { return i }
        if let t = asked[key] { return await t.value }
        guard let url = Self.address(template, px) else { return nil }
        let net = net
        let t = Task<UIImage?, Never> {
            let i = await Self.load(url, px, net)
            if let i {
                memory.setObject(i, forKey: key as NSString, cost: Int(i.size.width * i.size.height * i.scale * i.scale) * 4)
                if (anySize(template)?.size.width ?? 0) < i.size.width { memory.setObject(i, forKey: template as NSString) }
            }
            asked[key] = nil
            return i
        }
        asked[key] = t
        return await t.value
    }

    @concurrent private nonisolated static func load(_ url: URL, _ px: Int, _ net: URLSession) async -> UIImage? {
        guard var got = try? await net.data(from: url) else { return nil }
        if url.host()?.contains("ytimg") == true, (got.1 as? HTTPURLResponse)?.statusCode == 404 || got.0.count < 2500,
           let small = URL(string: url.absoluteString.replacing("hq720", with: "hqdefault")), let again = try? await net.data(from: small) { got = again }
        guard let src = CGImageSourceCreateWithData(got.0 as CFData, nil) else { return nil }
        let opts = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true, kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: url.host()?.contains("ytimg") == true ? px * 16 / 9 : px] as [CFString: Any]
        guard var cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        // a still is wide, the smaller size with bars above and below: keep the square in the middle
        if cg.width != cg.height {
            let bars = abs(Double(cg.width) / Double(cg.height) - 4.0 / 3) < 0.02 && url.host()?.contains("ytimg") == true
            let side = bars ? Int(Double(cg.height) * 0.75) : min(cg.width, cg.height)
            cg = cg.cropping(to: CGRect(x: (cg.width - side) / 2, y: (cg.height - side) / 2, width: side, height: side)) ?? cg
        }
        return UIImage(cgImage: cg)
    }

    private var lights: [String: Light] = [:]
    func light(_ template: String) async -> Light? {
        if let l = lights[template] { return l }
        guard let i = await image(template, 160), let l = await Light.from(i) else { return nil }
        if lights.count > 60 { lights.removeAll() }
        lights[template] = l
        return l
    }
    func litAlready(_ template: String) -> Light? { lights[template] }
}

/// A sleeve as the light in the room: blurred once, small, and never so bright that white words on it can't be read.
nonisolated struct Light: Sendable {
    let image: UIImage, tint: Color

    @concurrent static func from(_ i: UIImage) async -> Light? {
        guard let cg = i.cgImage else { return nil }
        let ci = CIImage(cgImage: cg), n = 64, k = CGFloat(n) / ci.extent.width
        let small = ci.transformed(by: CGAffineTransform(scaleX: k, y: k))
        let tone = CIFilter.colorControls(); tone.inputImage = small.clampedToExtent(); tone.saturation = 1.5; tone.contrast = 1; tone.brightness = 0
        let blur = CIFilter.gaussianBlur(); blur.inputImage = tone.outputImage; blur.radius = 9
        let box = CGRect(x: 0, y: 0, width: n, height: n)
        guard let made = blur.outputImage?.cropped(to: box), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var px = [UInt8](repeating: 0, count: n * n * 4)
        CIContext(options: [.workingColorSpace: NSNull()]).render(made, toBitmap: &px, rowBytes: n * 4, bounds: box, format: .RGBA8, colorSpace: nil)
        // how bright it is where it is brightest, the way the eye measures
        func lin(_ v: UInt8) -> Double { let c = Double(v) / 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        func srgb(_ v: Double) -> Double { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        var y: [Double] = [], sum = (0.0, 0.0, 0.0)
        for q in stride(from: 0, to: px.count, by: 4) {
            let r = lin(px[q]), g = lin(px[q + 1]), b = lin(px[q + 2])
            y.append(0.2126 * r + 0.7152 * g + 0.0722 * b); sum = (sum.0 + r, sum.1 + g, sum.2 + b)
        }
        let top = y.sorted()[Int(Double(y.count) * 0.94)], dim = min(1, 0.082 / max(top, 0.001))
        for q in stride(from: 0, to: px.count, by: 4) { for c in 0 ..< 3 { px[q + c] = UInt8(min(255, srgb(lin(px[q + c]) * dim) * 255)) } }
        guard let give = CGDataProvider(data: Data(px) as CFData),
              let out = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: give, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        let m = Double(y.count)
        return Light(image: UIImage(cgImage: out), tint: Color(red: srgb(sum.0 / m * dim), green: srgb(sum.1 / m * dim), blue: srgb(sum.2 / m * dim)))
    }
}

struct Cover: View {
    let template: String
    var side: CGFloat
    var corner: CGFloat = 4
    @State private var image: UIImage?
    @Environment(\.displayScale) private var scale

    init(_ s: Song, _ side: CGFloat, corner: CGFloat = 4) { template = s.c; self.side = side; self.corner = corner }
    init(_ address: String, _ side: CGFloat, corner: CGFloat = 4) { template = address; self.side = side; self.corner = corner }

    var body: some View {
        let px = Int(side * scale)
        ZStack {
            Color.white.opacity(0.06)
            if let i = image ?? Covers.shared.ready(template, px) ?? Covers.shared.anySize(template) { Image(uiImage: i).resizable().scaledToFill().transition(.opacity) }
        }
        .frame(width: side, height: side).clipShape(.rect(cornerRadius: corner))
        .task(id: template) {
            if let i = Covers.shared.ready(template, px) { image = i; return }
            image = nil
            let i = await Covers.shared.image(template, px)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.15)) { image = i }
        }
        .accessibilityHidden(true)
    }
}
