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

    func image(_ template: String, _ px: Int) async -> UIImage? {
        let key = "\(template)#\(px)"
        if let i = memory.object(forKey: key as NSString) { return i }
        if let t = asked[key] { return await t.value }
        guard let url = Self.address(template, px) else { return nil }
        let net = net
        let t = Task<UIImage?, Never> {
            let i = await Self.load(url, px, net)
            if let i { memory.setObject(i, forKey: key as NSString, cost: Int(i.size.width * i.size.height * i.scale * i.scale) * 4) }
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

    /// The sleeve as light in the room: blurred once, small, and scaled up.
    @concurrent nonisolated static func glow(_ i: UIImage) async -> UIImage? {
        guard let cg = i.cgImage else { return nil }
        let ci = CIImage(cgImage: cg), k = 96 / ci.extent.width
        let small = ci.transformed(by: CGAffineTransform(scaleX: k, y: k))
        let blur = CIFilter.gaussianBlur(); blur.inputImage = small.clampedToExtent(); blur.radius = 17
        let tone = CIFilter.colorControls(); tone.inputImage = blur.outputImage; tone.saturation = 1.35; tone.brightness = -0.06; tone.contrast = 0.92
        guard let out = tone.outputImage?.cropped(to: small.extent), let made = CIContext().createCGImage(out, from: small.extent) else { return nil }
        return UIImage(cgImage: made)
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
            if let i = image ?? Covers.shared.ready(template, px) { Image(uiImage: i).resizable().scaledToFill().transition(.opacity) }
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
