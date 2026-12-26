import SwiftUI

/// The marks of the web page, drawn on the same 24-point grid with the same pen.
enum Glyph {
    case play, pause, next, prev, heart, heartFull, mix, find, day, shelf, no, words, list, down, more, out, person, grid1, grid3, grid5, grid9, back, talk, check, up, loop, grip, minus, disc

    var isFilled: Bool { [.play, .pause, .next, .prev, .heartFull, .grid5, .grid9].contains(self) }

    func path() -> Path {
        var p = Path()
        func l(_ pts: [(CGFloat, CGFloat)], close: Bool = false) {
            p.move(to: CGPoint(x: pts[0].0, y: pts[0].1))
            for q in pts.dropFirst() { p.addLine(to: CGPoint(x: q.0, y: q.1)) }
            if close { p.closeSubpath() }
        }
        func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: CGFloat) { p.addRoundedRect(in: CGRect(x: x, y: y, width: w, height: h), cornerSize: CGSize(width: c, height: c)) }
        func squares(_ n: Int, _ gap: CGFloat) {
            let side = (16 - gap * CGFloat(n - 1)) / CGFloat(n)
            for i in 0 ..< n { for j in 0 ..< n { r(4 + CGFloat(i) * (side + gap), 4 + CGFloat(j) * (side + gap), side, side, n > 2 ? 0.6 : 1.4) } }
        }
        switch self {
        case .play:
            p.move(to: CGPoint(x: 7.5, y: 4.9)); p.addQuadCurve(to: CGPoint(x: 9.3, y: 3.8), control: CGPoint(x: 7.5, y: 3))
            p.addLine(to: CGPoint(x: 20.3, y: 10.9)); p.addQuadCurve(to: CGPoint(x: 20.3, y: 13), control: CGPoint(x: 21.5, y: 12))
            p.addLine(to: CGPoint(x: 9.3, y: 20.2)); p.addQuadCurve(to: CGPoint(x: 7.5, y: 19.1), control: CGPoint(x: 7.5, y: 21)); p.closeSubpath()
        case .pause: r(6, 4.5, 4.2, 15, 1.3); r(13.8, 4.5, 4.2, 15, 1.3)
        case .next: l([(5, 5), (15.8, 12), (5, 19)], close: true); r(17, 4.8, 2.6, 14.4, 1.2)
        case .prev: l([(19, 5), (8.2, 12), (19, 19)], close: true); r(4.4, 4.8, 2.6, 14.4, 1.2)
        case .heart, .heartFull:
            p.move(to: CGPoint(x: 12, y: 20)); p.addCurve(to: CGPoint(x: 4.5, y: 9.8), control1: CGPoint(x: 12, y: 20), control2: CGPoint(x: 4.5, y: 15.4))
            p.addCurve(to: CGPoint(x: 12, y: 7), control1: CGPoint(x: 4.5, y: 5.6), control2: CGPoint(x: 9.6, y: 4))
            p.addCurve(to: CGPoint(x: 19.5, y: 9.8), control1: CGPoint(x: 14.4, y: 4), control2: CGPoint(x: 19.5, y: 5.6))
            p.addCurve(to: CGPoint(x: 12, y: 20), control1: CGPoint(x: 19.5, y: 15.4), control2: CGPoint(x: 12, y: 20)); p.closeSubpath()
        case .mix:
            p.move(to: CGPoint(x: 4, y: 7)); p.addLine(to: CGPoint(x: 7.5, y: 7)); p.addCurve(to: CGPoint(x: 16.5, y: 17), control1: CGPoint(x: 11.5, y: 7), control2: CGPoint(x: 12.5, y: 17)); p.addLine(to: CGPoint(x: 20, y: 17))
            p.move(to: CGPoint(x: 4, y: 17)); p.addLine(to: CGPoint(x: 7.5, y: 17)); p.addQuadCurve(to: CGPoint(x: 11, y: 14), control: CGPoint(x: 9.5, y: 17))
            p.move(to: CGPoint(x: 13, y: 10)); p.addQuadCurve(to: CGPoint(x: 16.5, y: 7), control: CGPoint(x: 14.5, y: 7)); p.addLine(to: CGPoint(x: 20, y: 7))
            l([(17.5, 4.5), (20, 7), (17.5, 9.5)]); l([(17.5, 14.5), (20, 17), (17.5, 19.5)])
        case .find: p.addEllipse(in: CGRect(x: 4.5, y: 4.5, width: 13, height: 13)); l([(16, 16), (20, 20)])
        case .day: r(4, 5.5, 16, 14.5, 2.5); l([(4, 10), (20, 10)]); l([(8.5, 3.5), (8.5, 7.5)]); l([(15.5, 3.5), (15.5, 7.5)])
        case .shelf: l([(5, 4.5), (5, 19.5)]); l([(9.5, 4.5), (9.5, 19.5)]); l([(14, 5), (18.5, 19.2)])
        case .no: l([(6.5, 6.5), (17.5, 17.5)]); l([(17.5, 6.5), (6.5, 17.5)])
        case .words: l([(4.5, 6), (15, 6)]); l([(4.5, 10), (19.5, 10)]); l([(4.5, 14), (12, 14)]); l([(4.5, 18), (17, 18)])
        case .list: l([(8.5, 6.5), (19.5, 6.5)]); l([(8.5, 12), (19.5, 12)]); l([(8.5, 17.5), (19.5, 17.5)]); for y in [6.5, 12, 17.5] { l([(4.5, y), (4.6, y)]) }
        case .down: l([(5.5, 9), (12, 15.5), (18.5, 9)])
        case .up: l([(5.5, 15), (12, 8.5), (18.5, 15)])
        case .back: l([(14.5, 5), (7.5, 12), (14.5, 19)])
        case .more: for x in [5.5, 12, 18.5] { p.addEllipse(in: CGRect(x: x - 0.9, y: 11.1, width: 1.8, height: 1.8)) }
        case .out: l([(13, 5), (19, 5), (19, 11)]); l([(19, 5), (11, 13)]); l([(17, 14), (17, 18.5), (5.5, 18.5), (5.5, 7), (10, 7)])
        case .person: p.addEllipse(in: CGRect(x: 8.2, y: 4.5, width: 7.6, height: 7.6)); p.move(to: CGPoint(x: 4.8, y: 20)); p.addCurve(to: CGPoint(x: 19.2, y: 20), control1: CGPoint(x: 5.6, y: 13.6), control2: CGPoint(x: 18.4, y: 13.6))
        case .grid1: for y in [4.0, 13.0] { r(4, y, 6.5, 6.5, 1.2); l([(13.5, y + 1.8), (20, y + 1.8)]); l([(13.5, y + 5), (17.5, y + 5)]) }
        case .grid3: squares(2, 3)
        case .grid5: squares(3, 2.6)
        case .grid9: squares(4, 2)
        case .talk: p.move(to: CGPoint(x: 6, y: 19.5)); p.addLine(to: CGPoint(x: 6, y: 16.6)); p.addCurve(to: CGPoint(x: 12, y: 4.8), control1: CGPoint(x: 1.6, y: 12), control2: CGPoint(x: 5, y: 4.8)); p.addCurve(to: CGPoint(x: 12, y: 18), control1: CGPoint(x: 22, y: 4.8), control2: CGPoint(x: 22, y: 18)); p.addQuadCurve(to: CGPoint(x: 6, y: 19.5), control: CGPoint(x: 8, y: 19.2))
        case .check: l([(5, 12.5), (10, 17.5), (19, 7)])
        case .loop:
            p.move(to: CGPoint(x: 5, y: 11)); p.addLine(to: CGPoint(x: 5, y: 9.5)); p.addQuadCurve(to: CGPoint(x: 8.5, y: 6), control: CGPoint(x: 5, y: 6)); p.addLine(to: CGPoint(x: 19, y: 6))
            l([(16, 3), (19, 6), (16, 9)])
            p.move(to: CGPoint(x: 19, y: 13)); p.addLine(to: CGPoint(x: 19, y: 14.5)); p.addQuadCurve(to: CGPoint(x: 15.5, y: 18), control: CGPoint(x: 19, y: 18)); p.addLine(to: CGPoint(x: 5, y: 18))
            l([(8, 21), (5, 18), (8, 15)])
        case .grip: l([(5, 9.5), (19, 9.5)]); l([(5, 14.5), (19, 14.5)])
        case .minus: p.addEllipse(in: CGRect(x: 4, y: 4, width: 16, height: 16)); l([(8.5, 12), (15.5, 12)])
        case .disc: p.addEllipse(in: CGRect(x: 4, y: 4, width: 16, height: 16)); p.addEllipse(in: CGRect(x: 10, y: 10, width: 4, height: 4))
        }
        return p
    }
}

struct GlyphView: View {
    let glyph: Glyph, size: CGFloat, pen: CGFloat
    init(_ g: Glyph, _ size: CGFloat = 22, pen: CGFloat = 1.75) { glyph = g; self.size = size; self.pen = pen }

    var body: some View {
        let k = size / 24, p = glyph.path().applying(CGAffineTransform(scaleX: k, y: k))
        Group {
            if glyph.isFilled { p.fill(style: FillStyle(eoFill: false)) }
            else { p.stroke(style: StrokeStyle(lineWidth: pen * k, lineCap: .round, lineJoin: .round)) }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// The name's mark: a line that comes round to the one who hears it.
struct Mark: View {
    var side: CGFloat = 42
    var body: some View {
        let k = side / 100
        ZStack {
            Path { p in
                p.move(to: CGPoint(x: 30, y: 74))
                p.addCurve(to: CGPoint(x: 80, y: 46), control1: CGPoint(x: 58, y: 78), control2: CGPoint(x: 80, y: 66))
                p.addCurve(to: CGPoint(x: 46, y: 24), control1: CGPoint(x: 80, y: 28), control2: CGPoint(x: 64, y: 18))
            }.applying(CGAffineTransform(scaleX: k, y: k)).stroke(Color.paper, style: StrokeStyle(lineWidth: 16 * k, lineCap: .round, lineJoin: .round))
            Circle().fill(Color.amber).frame(width: 28 * k, height: 28 * k).position(x: 50 * k, y: 50 * k)
        }.frame(width: side, height: side).accessibilityHidden(true)
    }
}
