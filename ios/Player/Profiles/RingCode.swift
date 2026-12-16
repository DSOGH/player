import CoreGraphics
import Foundation

/// Player's round friend code: five rings of dashes around a white disc (your photo sits in the middle).
///
/// The innermost ring is a fixed pattern that tells the scanner which way up the code is. The other four
/// rings hold 148 slots: a 56-bit token with a CRC-16, written twice, mixed with a fixed pattern so the
/// rings always look busy. A lit dash (white or grey) is a 1; a faint dash is a 0. The token is a short
/// pointer: the actual friend invite is posted, encrypted with a key made from the token, to the relay.
///
/// Only Foundation + CoreGraphics here, so the same file builds into a small command-line check in CI.
enum RingCode {
    static let rings: [(r: Double, n: Int)] = [(0.42, 22), (0.53, 28), (0.64, 34), (0.75, 40), (0.86, 46)]
    static let thick = 0.062
    static let disc = 0.30
    /// where the photo / initial goes (fraction of the code's radius)
    static let avatar = 0.235
    static let sync: [Bool] = "1100010100100110111101".map { $0 == "1" }
    static let dataCount = 148
    static let mask: [Bool] = {
        var x: UInt32 = 0x9E37_79B9
        var out: [Bool] = []
        for _ in 0..<dataCount {
            x ^= x << 13
            x ^= x >> 17
            x ^= x << 5
            out.append((x >> 7) & 1 == 1)
        }
        return out
    }()

    static let tokenLimit: UInt64 = 1 << 56
    static func newToken() -> UInt64 { UInt64.random(in: 1..<tokenLimit) }

    // MARK: - bits

    static func crc16(_ bytes: [UInt8]) -> UInt16 {
        var c: UInt16 = 0xFFFF
        for b in bytes {
            c ^= UInt16(b) << 8
            for _ in 0..<8 { c = c & 0x8000 != 0 ? (c << 1) ^ 0x1021 : c << 1 }
        }
        return c
    }

    static func bytes(_ t: UInt64) -> [UInt8] { (0..<7).map { UInt8((t >> UInt64(8 * (6 - $0))) & 0xFF) } }

    private static func copyBits(_ token: UInt64) -> [Bool] {
        let t = token & (tokenLimit - 1)
        let crc = crc16(bytes(t))
        var out: [Bool] = []
        for i in 0..<56 { out.append((t >> UInt64(55 - i)) & 1 == 1) }
        for i in 0..<16 { out.append((crc >> UInt16(15 - i)) & 1 == 1) }
        return out
    }

    /// every ring's slots, innermost first
    static func encode(_ token: UInt64) -> [[Bool]] {
        let c = copyBits(token)
        var stream = c + c + [false, false, false, false]
        for i in stream.indices { stream[i] = stream[i] != mask[i] }
        var out = [sync]
        var k = 0
        for ring in rings.dropFirst() {
            out.append(Array(stream[k..<k + ring.n]))
            k += ring.n
        }
        return out
    }

    /// runs of equal slots (not joined across the top, so the sync ring has a clear start)
    private static func runs(_ b: [Bool]) -> [(Int, Int, Bool)] {
        var out: [(Int, Int, Bool)] = []
        var i = 0
        while i < b.count {
            var j = i
            while j + 1 < b.count, b[j + 1] == b[i] { j += 1 }
            out.append((i, j, b[i]))
            i = j + 1
        }
        return out
    }

    private static func hash32(_ a: Int, _ b: Int) -> UInt32 {
        var h = UInt32(truncatingIfNeeded: (a &* 73_856_093) ^ (b &* 19_349_663))
        h ^= h >> 13
        h = h &* 0x5BD1_E995
        h ^= h >> 15
        return h
    }

    // MARK: - drawing

    /// Draws the code into a `size`×`size` square at the origin. The context must have y growing downward.
    static func draw(_ token: UInt64, in ctx: CGContext, size: CGFloat, faint: CGFloat = 0.13) {
        let R = Double(size) / 2, cx = R, cy = R
        let rgb = CGColorSpaceCreateDeviceRGB()
        func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
            CGColor(colorSpace: rgb, components: [r / 255, g / 255, b / 255, a]) ?? CGColor(gray: r / 255, alpha: a)
        }
        ctx.setFillColor(color(20, 20, 22))
        ctx.fillEllipse(in: CGRect(x: 0, y: 0, width: size, height: size))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let white = color(250, 250, 252), grey = color(150, 150, 158), dim = color(255, 255, 255, faint)
        for (ri, (ring, bits)) in zip(rings, encode(token)).enumerated() {
            let r = ring.r * R, w = thick * R
            let slot = 2 * Double.pi / Double(ring.n)
            let pad = (w / 2 + 0.018 * R) / r
            ctx.setLineWidth(CGFloat(w))
            for (i, j, on) in runs(bits) {
                let a0 = -Double.pi / 2 + Double(i) * slot + pad
                let a1 = -Double.pi / 2 + Double(j + 1) * slot - pad
                let path = CGMutablePath()
                let steps = max(2, Int((a1 - a0) * r / 2))
                for k in 0...steps {
                    let a = a0 + (a1 - a0) * Double(k) / Double(steps)
                    let p = CGPoint(x: cx + r * cos(a), y: cy + r * sin(a))
                    if k == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                ctx.addPath(path)
                ctx.setStrokeColor(on ? (hash32(ri, i) % 100 >= 35 ? white : grey) : dim)
                ctx.strokePath()
            }
        }
        let d = disc * R
        ctx.setFillColor(color(255, 255, 255))
        ctx.fillEllipse(in: CGRect(x: cx - d, y: cy - d, width: 2 * d, height: 2 * d))
    }

    /// the code as a picture, `pixels` wide (transparent outside the circle)
    static func image(_ token: UInt64, pixels: Int) -> CGImage? {
        guard pixels > 8, let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(pixels))
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        draw(token, in: ctx, size: CGFloat(pixels))
        return ctx.makeImage()
    }

    // MARK: - reading

    /// A grey (luma) picture, e.g. a camera frame's Y plane
    struct Gray {
        let p: UnsafePointer<UInt8>
        let w: Int, h: Int, rb: Int

        @inline(__always) func at(_ x: Double, _ y: Double) -> Double {
            let xs = min(max(x, 0), Double(w) - 1.001), ys = min(max(y, 0), Double(h) - 1.001)
            let x0 = Int(xs), y0 = Int(ys)
            let fx = xs - Double(x0), fy = ys - Double(y0)
            let i = y0 * rb + x0
            let a = Double(p[i]), b = Double(p[i + 1]), c = Double(p[i + rb]), d = Double(p[i + rb + 1])
            return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
        }
    }

    /// where the code is: image = c + A·u / (1 + p·u), for u in the code's own units (radius 1)
    struct Pose {
        var cx: Double, cy: Double
        var a: Double, b: Double, c: Double, d: Double     // A = [[a, b], [c, d]]
        var px = 0.0, py = 0.0

        func scaled(_ s: Double) -> Pose { var q = self; q.a *= s; q.b *= s; q.c *= s; q.d *= s; return q }

        @inline(__always) func point(_ r: Double, _ cosA: Double, _ sinA: Double) -> (Double, Double) {
            var ux = r * cosA, uy = r * sinA
            let wq = 1 + px * ux + py * uy
            ux /= wq
            uy /= wq
            return (cx + a * ux + b * uy, cy + c * ux + d * uy)
        }
    }

    /// Finds and reads a code roughly inside the circle (`gx`, `gy`, radius `gr`) — the scanner's guide.
    /// Returns the token, or nil.
    static func decode(_ img: Gray, gx: Double, gy: Double, gr: Double) -> UInt64? {
        guard gr > 20, var pose = findDisc(img, gx: gx, gy: gy, gr: gr) else { return nil }
        pose = refine(img, pose)

        // which way round: line the sync ring up with its pattern (either direction, in case of a mirror)
        let r0 = rings[0].r, n0 = rings[0].n
        let N = n0 * 16
        var v = [Double](repeating: 0, count: N)
        for j in 0..<N {
            let a = Double(j) * 2 * .pi / Double(N)
            let ca = cos(a), sa = sin(a)
            var t = 0.0
            for dr in [-0.012, 0, 0.012] {
                let q = pose.point(r0 + dr, ca, sa)
                t += img.at(q.0, q.1)
            }
            v[j] = t / 3
        }
        normalize(&v)
        let pad = (thick / 2 + 0.018) / r0
        let slot = 2 * Double.pi / Double(n0)
        var tmpl = [Double](repeating: 0, count: N)
        for j in 0..<N {
            let a = Double(j) * 2 * .pi / Double(N)
            let i = min(n0 - 1, Int(a / slot))
            let f = a - Double(i) * slot
            var on = sync[i]
            if on {
                let prevOn = i > 0 && sync[i - 1]
                let nextOn = i + 1 < n0 && sync[i + 1]
                if (f < pad && !prevOn) || (f > slot - pad && !nextOn) { on = false }
            }
            tmpl[j] = on ? 1 : 0
        }
        normalize(&tmpl)
        var best = (score: -9.0, k: 0, dir: 1)
        for dir in [1, -1] {
            for k in 0..<N {
                var s = 0.0
                for j in 0..<N {
                    let idx = ((k + dir * j) % N + N) % N
                    s += v[idx] * tmpl[j]
                }
                s /= Double(N)
                if s > best.score { best = (s, k, dir) }
            }
        }
        guard best.score >= 0.45 else { return nil }

        func slotValues(_ ring: (r: Double, n: Int)) -> [Double] {
            let sl = 2 * Double.pi / Double(ring.n)
            return (0..<ring.n).map { i in
                let a = -Double.pi / 2 + (Double(i) + 0.5) * sl
                var tot = 0.0
                for dr in [-0.012, 0, 0.012] {
                    var m = 0.0
                    for o in [-0.22, -0.11, 0, 0.11, 0.22] {
                        let phi = 2 * Double.pi * Double(best.k) / Double(N) + Double(best.dir) * (a + o * sl + .pi / 2)
                        let q = pose.point(ring.r + dr, cos(phi), sin(phi))
                        m += img.at(q.0, q.1)
                    }
                    tot += m / 5
                }
                return tot / 3
            }
        }
        let vals = rings.dropFirst().flatMap { slotValues($0) }
        let zs = slotValues(rings[0])
        // the faint level comes from the sync ring (known 0s); lit dashes are well above it, grey ones too
        let zeros = zip(zs, sync).filter { !$0.1 }.map { $0.0 }.sorted()
        let z = zeros[zeros.count / 2]
        let hi = percentile(vals + zs, 0.92)
        let T = z + 0.28 * (hi - z)
        let e = vals.enumerated().map { i, x in (x - T) * (mask[i] ? -1 : 1) }

        func token(_ ev: ArraySlice<Double>) -> UInt64? {
            var t: UInt64 = 0, crc: UInt16 = 0
            for (i, x) in ev.enumerated() {
                if i < 56 { t = (t << 1) | (x > 0 ? 1 : 0) } else { crc = (crc << 1) | (x > 0 ? 1 : 0) }
            }
            return crc16(bytes(t)) == crc ? t : nil
        }
        let a = e[0..<72], b = e[72..<144]
        let comb = zip(a, b).map { $0 + $1 }
        for ev in [a, b, comb[...]] {
            if let t = token(ev) { return t }
        }
        // one more chance: flip one of the least certain bits
        for j in comb.indices.sorted(by: { abs(comb[$0]) < abs(comb[$1]) }).prefix(8) {
            var c = comb
            c[j] = -c[j]
            if let t = token(c[...]) { return t }
        }
        return nil
    }

    private static func normalize(_ v: inout [Double]) {
        let n = Double(v.count)
        let mean = v.reduce(0, +) / n
        let sd = (v.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / n).squareRoot() + 1e-6
        for i in v.indices { v[i] = (v[i] - mean) / sd }
    }

    private static func percentile(_ v: [Double], _ q: Double) -> Double {
        let s = v.sorted()
        let pos = q * Double(s.count - 1)
        let i = Int(pos)
        guard i + 1 < s.count else { return s[s.count - 1] }
        return s[i] + (pos - Double(i)) * (s[i + 1] - s[i])
    }

    /// the white disc in the middle: the biggest round bright blob near the guide (not touching its edge)
    private static func findDisc(_ img: Gray, gx: Double, gy: Double, gr: Double) -> Pose? {
        let st = 2
        let x0 = max(0, Int(gx - 1.3 * gr)), x1 = min(img.w, Int(gx + 1.3 * gr))
        let y0 = max(0, Int(gy - 1.3 * gr)), y1 = min(img.h, Int(gy + 1.3 * gr))
        let sw = (x1 - x0 + st - 1) / st, sh = (y1 - y0 + st - 1) / st
        guard sw > 8, sh > 8 else { return nil }
        var sub = [UInt8](repeating: 0, count: sw * sh)
        var hist = [Int](repeating: 0, count: 256)
        for sy in 0..<sh {
            let row = (y0 + sy * st) * img.rb
            for sx in 0..<sw {
                let v = img.p[row + x0 + sx * st]
                sub[sy * sw + sx] = v
                hist[Int(v)] += 1
            }
        }
        func level(_ q: Double) -> Double {
            let target = Int(Double(sw * sh) * q)
            var acc = 0
            for (v, c) in hist.enumerated() {
                acc += c
                if acc > target { return Double(v) }
            }
            return 255
        }
        let lo = level(0.05), hi = level(0.995)
        guard hi - lo >= 40 else { return nil }
        let T = (lo + hi) / 2
        let minF = Double.pi * pow(disc * 0.55 * gr / Double(st), 2)
        let maxF = Double.pi * pow(disc * 1.6 * gr / Double(st), 2)
        var seen = [Bool](repeating: false, count: sw * sh)
        var rowMin = [Int](repeating: Int.max, count: sh), rowMax = [Int](repeating: -1, count: sh)
        var stack: [Int] = []
        var best: (F: Int, rows: [(Int, Int, Int)])?
        for start in 0..<(sw * sh) where !seen[start] && Double(sub[start]) > T {
            seen[start] = true
            stack.removeAll(keepingCapacity: true)
            stack.append(start)
            var touched: [Int] = []
            var touch = false, n = 0
            while let i = stack.popLast() {
                n += 1
                let y = i / sw, x = i % sw
                if y == 0 || x == 0 || y == sh - 1 || x == sw - 1 { touch = true }
                if rowMax[y] < 0 { touched.append(y) }
                rowMin[y] = min(rowMin[y], x)
                rowMax[y] = max(rowMax[y], x)
                @inline(__always) func visit(_ j: Int) {
                    if !seen[j] && Double(sub[j]) > T {
                        seen[j] = true
                        stack.append(j)
                    }
                }
                if y > 0 { visit(i - sw) }
                if y < sh - 1 { visit(i + sw) }
                if x > 0 { visit(i - 1) }
                if x < sw - 1 { visit(i + 1) }
            }
            defer { for y in touched { rowMin[y] = Int.max; rowMax[y] = -1 } }
            guard !touch, n >= 20 else { continue }
            var F = 0, bx0 = Int.max, bx1 = -1
            for y in touched {
                F += rowMax[y] - rowMin[y] + 1
                bx0 = min(bx0, rowMin[y])
                bx1 = max(bx1, rowMax[y])
            }
            guard Double(F) >= minF, Double(F) <= maxF, let by0 = touched.min(), let by1 = touched.max() else { continue }
            let bw = Double(bx1 - bx0 + 1), bh = Double(by1 - by0 + 1)
            guard bw / bh > 0.55, bw / bh < 1.8, Double(F) / (bw * bh) >= 0.62 else { continue }
            if best == nil || F > best!.F { best = (F, touched.map { ($0, rowMin[$0], rowMax[$0]) }) }
        }
        guard let rows = best?.rows else { return nil }
        var s0 = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, syy = 0.0, sxy = 0.0
        let fs = Double(st)
        for (y, a, b) in rows {
            let Y = Double(y0) + (Double(y) + 0.5) * fs - 0.5
            for x in a...b {
                let X = Double(x0) + (Double(x) + 0.5) * fs - 0.5
                s0 += 1; sx += X; sy += Y; sxx += X * X; syy += Y * Y; sxy += X * Y
            }
        }
        let mx = sx / s0, my = sy / s0
        let cxx = sxx / s0 - mx * mx + fs * fs / 12, cyy = syy / s0 - my * my + fs * fs / 12, cxy = sxy / s0 - mx * my
        let det = cxx * cyy - cxy * cxy
        guard det > 0 else { return nil }
        let s = det.squareRoot(), t = (cxx + cyy + 2 * s).squareRoot()
        let k = 2 / disc
        return Pose(cx: mx, cy: my, a: (cxx + s) / t * k, b: cxy / t * k, c: cxy / t * k, d: (cyy + s) / t * k)
    }

    /// fit the pose to the rings themselves: scale, centre and tilt
    private static func refine(_ img: Gray, _ start: Pose) -> Pose {
        let count = 160
        let cs = (0..<count).map { cos(Double($0) * 2 * .pi / Double(count)) }
        let sn = (0..<count).map { sin(Double($0) * 2 * .pi / Double(count)) }
        func score(_ q: Pose) -> Double {
            var tot = 0.0
            for ring in rings {
                var on = 0.0, off = 0.0
                for i in 0..<count {
                    let a = q.point(ring.r, cs[i], sn[i])
                    on += img.at(a.0, a.1)
                    let b = q.point(ring.r + 0.055, cs[i], sn[i])
                    off += img.at(b.0, b.1)
                }
                tot += (on - off) / Double(count)
            }
            return tot
        }
        let base = start
        var s = 1.0, cx = start.cx, cy = start.cy, px = 0.0, py = 0.0
        func pose(_ s: Double, _ cx: Double, _ cy: Double, _ px: Double, _ py: Double) -> Pose {
            var q = base.scaled(s)
            q.cx = cx; q.cy = cy; q.px = px; q.py = py
            return q
        }
        func bestScale(_ values: [Double]) {
            var b = (-Double.infinity, s)
            for v in values {
                let sc = score(pose(v, cx, cy, px, py))
                if sc > b.0 { b = (sc, v) }
            }
            s = b.1
        }
        func centre(_ step: Double) {
            var b = (score(pose(s, cx, cy, px, py)), cx, cy)
            for dx in [-1.0, 0, 1] {
                for dy in [-1.0, 0, 1] where dx != 0 || dy != 0 {
                    let ux = dx * step, uy = dy * step
                    let nx = cx + (base.a * ux + base.b * uy) * s, ny = cy + (base.c * ux + base.d * uy) * s
                    let sc = score(pose(s, nx, ny, px, py))
                    if sc > b.0 { b = (sc, nx, ny) }
                }
            }
            cx = b.1
            cy = b.2
        }
        func tilt(_ candidates: [(Double, Double)]) {
            var b = (-Double.infinity, px, py)
            for (x, y) in candidates {
                let sc = score(pose(s, cx, cy, x, y))
                if sc > b.0 { b = (sc, x, y) }
            }
            px = b.1
            py = b.2
        }
        bestScale((0...24).map { 0.88 + 0.01 * Double($0) })
        centre(0.02)
        let g = (0...8).map { -0.3 + 0.075 * Double($0) }
        tilt(g.flatMap { a in g.map { (a, $0) } })
        for step in [0.03, 0.012] {
            let ox = px, oy = py
            tilt([-1.0, 0, 1].flatMap { a in [-1.0, 0, 1].map { (ox + a * step, oy + $0 * step) } })
            centre(step / 1.5)
            let s0 = s
            bestScale((0...8).map { s0 - 0.02 + 0.005 * Double($0) })
        }
        return pose(s, cx, cy, px, py)
    }
}
