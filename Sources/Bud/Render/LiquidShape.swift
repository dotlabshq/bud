import Accelerate
import CoreGraphics

/// Merges an invisible copy of the Dock and the drops into one glass:
/// capsules → Gaussian blur → threshold → outline. The result is the path of the part outside the Dock.
/// Computed on a 1-unit grid in reference space; edges are smooth because the outline is interpolated.
final class LiquidShape {
    struct Outline {
        /// The glass visible outside the Dock.
        var body: CGPath
        /// Outline of all the glass including the Dock; the edge line follows it, so no line appears where it meets the Dock.
        var edge: CGPath

        static let empty = Outline(body: CGMutablePath(), edge: CGMutablePath())
    }

    private let x0: Int, y0: Int, width: Int, height: Int
    private let source: [Float]         // the Dock only
    private var dockOnly: [Float]       // the blurred Dock
    private let kernel: [Float]

    init(layout: DropLayout) {
        let dock: (rect: CGRect, radius: Double)
        switch layout {
        case .dock:
            x0 = Int(K.D) - 60; width = 520; y0 = Int(K.CY) - 60; height = 120
            dock = (CGRect(x: K.D - 350, y: K.CY - K.dockH / 2, width: 350, height: K.dockH), K.dockRadius)
        case .corner:
            x0 = Int(K.cornerRight) - 500; width = 530; y0 = Int(K.cornerEdgeY) - 120; height = 150
            dock = (CGRect(x: K.cornerRight - 800, y: K.cornerEdgeY, width: 1200, height: 200), 0)
        }
        let r = Int(K.blurSigma * 3)
        let raw = (-r...r).map { exp(-Double($0 * $0) / (2 * K.blurSigma * K.blurSigma)) }
        let sum = raw.reduce(0, +)
        kernel = raw.map { Float($0 / sum) }
        var s = [Float](repeating: 0, count: width * height)
        Self.fill(&s, x0, y0, width, height, dock.rect, dock.radius)
        source = s
        dockOnly = []
        dockOnly = blur(s)
    }

    func outline(_ drops: [Drop]) -> Outline {
        var field = source
        for d in drops {
            let w = max(4, d.w), h = max(4, d.h)
            Self.fill(&field, x0, y0, width, height, CGRect(x: d.x - w / 2, y: d.y - h / 2, width: w, height: h), min(w, h) / 2)
        }
        field = blur(field)
        let c = Float(K.threshold)
        // Everything inside the Dock's own outline is dropped; without drops the two fields are equal and nothing is left.
        // Where a drop contributes, the border moves in by `dockOverlap` (slope at the edge ≈ 0.4 / sigma).
        let overlap = Float(K.dockOverlap * 0.4 / K.blurSigma)
        var outside = field
        for i in outside.indices {
            let added = min(1, max(0, (field[i] - dockOnly[i]) * 8))
            outside[i] = min(outside[i], 2 * c + added * overlap - dockOnly[i])
        }
        return Outline(body: contour(outside, level: c, closed: true), edge: contour(field, level: c, closed: false))
    }

    // MARK: - Field

    /// Fills a rounded rectangle with smooth edges.
    private static func fill(_ f: inout [Float], _ x0: Int, _ y0: Int, _ width: Int, _ height: Int, _ r: CGRect, _ radius: Double) {
        let xs = max(0, Int(r.minX) - x0 - 1)..<min(width, max(0, Int(r.maxX.rounded(.up)) - x0 + 2))
        let ys = max(0, Int(r.minY) - y0 - 1)..<min(height, max(0, Int(r.maxY.rounded(.up)) - y0 + 2))
        guard !xs.isEmpty, !ys.isEmpty else { return }
        let hw = r.width / 2 - radius, hh = r.height / 2 - radius
        for y in ys {
            let qy = abs(Double(y + y0) - r.midY) - hh
            for x in xs {
                let qx = abs(Double(x + x0) - r.midX) - hw
                let ox = max(qx, 0), oy = max(qy, 0)
                let distance = (ox * ox + oy * oy).squareRoot() + min(max(qx, qy), 0) - radius
                let a = Float(min(1, max(0, 0.5 - distance)))
                let i = y * width + x
                f[i] += a * (1 - f[i])
            }
        }
    }

    private func blur(_ input: [Float]) -> [Float] {
        var input = input
        var out = [Float](repeating: 0, count: input.count)
        let rowBytes = width * MemoryLayout<Float>.stride
        input.withUnsafeMutableBufferPointer { i in
            out.withUnsafeMutableBufferPointer { o in
                var src = vImage_Buffer(data: i.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
                var dst = vImage_Buffer(data: o.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
                _ = vImageSepConvolve_PlanarF(&src, &dst, nil, 0, 0, kernel, UInt32(kernel.count), kernel, UInt32(kernel.count),
                                              0, 0, vImage_Flags(kvImageEdgeExtend))
            }
        }
        return out
    }

    // MARK: - Outline (marching squares)

    /// Edge number: horizontal edge 2·i, vertical edge 2·i+1 (i = left / top corner). Pieces always join in the same direction.
    private func contour(_ f: [Float], level c: Float, closed: Bool) -> CGPath {
        var next = [Int32](repeating: -1, count: 2 * f.count)
        var hasPrevious = [Bool](repeating: false, count: 2 * f.count)
        var starts: [Int] = []
        func link(_ a: Int, _ b: Int) { next[a] = Int32(b); hasPrevious[b] = true; starts.append(a) }

        for y in 0..<(height - 1) {
            for x in 0..<(width - 1) {
                let i = y * width + x
                let tl = f[i], tr = f[i + 1], bl = f[i + width], br = f[i + width + 1]
                let bits = (tl > c ? 8 : 0) | (tr > c ? 4 : 0) | (br > c ? 2 : 0) | (bl > c ? 1 : 0)
                if bits == 0 || bits == 15 { continue }
                let t = 2 * i, l = 2 * i + 1, b = 2 * (i + width), r = 2 * (i + 1) + 1
                switch bits {
                case 1: link(l, b)
                case 2: link(b, r)
                case 3: link(l, r)
                case 4: link(r, t)
                case 6: link(b, t)
                case 7: link(l, t)
                case 8: link(t, l)
                case 9: link(t, b)
                case 11: link(t, r)
                case 12: link(r, l)
                case 13: link(r, b)
                case 14: link(b, l)
                default:
                    let joined = (tl + tr + bl + br) / 4 > c
                    if bits == 5 { if joined { link(l, t); link(r, b) } else { link(l, b); link(r, t) } }
                    else { if joined { link(t, r); link(b, l) } else { link(t, l); link(b, r) } }
                }
            }
        }

        func point(_ e: Int) -> CGPoint {
            let i = e / 2, x = Double(i % width + x0), y = Double(i / width + y0)
            let a = f[i], b = e % 2 == 0 ? f[i + 1] : f[i + width]
            let k = Double((c - a) / (b - a))
            return e % 2 == 0 ? CGPoint(x: x + k, y: y) : CGPoint(x: x, y: y + k)
        }

        let path = CGMutablePath()
        func trace(_ start: Int) {
            guard next[start] >= 0 else { return }
            path.move(to: point(start))
            var e = start
            while next[e] >= 0 {
                let n = Int(next[e])
                next[e] = -1
                if n == start { path.closeSubpath(); return }
                path.addLine(to: point(n))
                e = n
            }
            if closed { path.closeSubpath() }
        }
        for s in starts where !hasPrevious[s] { trace(s) }   // the ones that enter at the grid's border
        starts.forEach(trace)
        return path
    }
}
