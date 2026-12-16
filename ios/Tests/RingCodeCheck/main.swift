// A quick self-check for RingCode, run by CI on the Mac before the app is built:
//   swiftc -O ios/Player/Profiles/RingCode.swift ios/Tests/RingCodeCheck/main.swift -o ringcheck && ./ringcheck
// It draws codes, spoils the pictures (turned, tilted, blurred, dim, noisy) and reads them back.
import CoreGraphics
import Foundation

var failed = false
func check(_ ok: Bool, _ what: String) {
    print((ok ? "ok    " : "FAIL  ") + what)
    if !ok { failed = true }
}

// 1. the same bits as the reference implementation
let ref = "11000101001001101111010000000101001110100110010100001110111001001011010110111000000011001011001110101001001011011101110100011000100000110101111001101111101000100010010011"
let bits = RingCode.encode(0x12_3456_789A_BCDE).flatMap { $0 }.map { $0 ? "1" : "0" }.joined()
check(bits == ref, "bits match the reference")
check(RingCode.crc16(RingCode.bytes(0x12_3456_789A_BCDE)) == 0x5E51, "crc16")

struct LCG {
    var s: UInt64
    mutating func next() -> Double {
        s = s &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(s >> 11) / Double(1 << 53)
    }
    mutating func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * next() }
}

/// a camera-like grey frame with the code somewhere near the middle
func scene(_ seed: UInt64, stress: Double) -> (pixels: [UInt8], w: Int, h: Int, token: UInt64, gr: Double) {
    var rng = LCG(s: seed &* 2_654_435_761 &+ 12345)
    let token = UInt64(rng.next() * Double(RingCode.tokenLimit - 2)) + 1
    let W = 720, H = 960
    let R = rng.range(170, 300)
    let blur = rng.range(0, 2.5 * stress)
    // draw small, then scale up = blur
    let k = max(1, 1 + blur * 0.6)
    let w = Int(Double(W) / k), h = Int(Double(H) / k)
    let gray = CGColorSpaceCreateDeviceGray()
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: gray,
                        bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    let bg = rng.range(0.08, 0.92)
    ctx.setFillColor(gray: bg, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.scaleBy(x: CGFloat(w) / CGFloat(W), y: CGFloat(h) / CGFloat(H))
    let cx = Double(W) / 2 + rng.range(-0.15, 0.15) * R, cy = Double(H) / 2 + rng.range(-0.15, 0.15) * R
    ctx.translateBy(x: CGFloat(cx), y: CGFloat(cy))
    ctx.rotate(by: CGFloat(rng.range(0, 2 * .pi)))
    // a tilted phone looks squashed one way
    let squash = 1 - rng.range(0, 0.13 * stress)
    let along = rng.range(0, .pi)
    ctx.rotate(by: CGFloat(along))
    ctx.scaleBy(x: 1, y: CGFloat(squash))
    ctx.rotate(by: CGFloat(-along))
    ctx.setFillColor(gray: 0.12, alpha: 1)
    ctx.fill(CGRect(x: -1.2 * R, y: -1.2 * R, width: 2.4 * R, height: 3.2 * R))
    if let img = RingCode.image(token, pixels: Int(2 * R)) {
        ctx.draw(img, in: CGRect(x: -R, y: -R, width: 2 * R, height: 2 * R))
    }
    // a "photo" in the middle
    let ar = RingCode.avatar * R
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: -ar, y: -ar, width: 2 * ar, height: 2 * ar))
    ctx.clip()
    let cell = ar / 6
    var y = -ar
    while y < ar {
        var x = -ar
        while x < ar {
            ctx.setFillColor(gray: rng.next(), alpha: 1)
            ctx.fill(CGRect(x: x, y: y, width: cell, height: cell))
            x += cell
        }
        y += cell
    }
    ctx.restoreGState()
    let small = ctx.makeImage()!
    let big = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W, space: gray,
                        bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    big.interpolationQuality = .high
    big.draw(small, in: CGRect(x: 0, y: 0, width: W, height: H))
    let raw = big.data!.assumingMemoryBound(to: UInt8.self)
    let gamma = rng.range(0.6, 1.6), lo = rng.range(0, 0.15), hi = rng.range(0.7, 1.0)
    let noise = rng.range(0, 0.03 * stress)
    var out = [UInt8](repeating: 0, count: W * H)
    for i in 0..<(W * H) {
        var v = lo + (hi - lo) * pow(Double(raw[i]) / 255, gamma)
        v += noise * (rng.next() + rng.next() + rng.next() - 1.5) * 2
        out[i] = UInt8(max(0, min(255, v * 255)))
    }
    return (out, W, H, token, R * rng.range(0.82, 1.2))
}

func run(_ n: Int, stress: Double) -> Int {
    var ok = 0, wrong = 0
    let t0 = Date()
    for s in 0..<n {
        let sc = scene(UInt64(s) + UInt64(stress * 1000), stress: stress)
        let got = sc.pixels.withUnsafeBufferPointer { p -> UInt64? in
            RingCode.decode(RingCode.Gray(p: p.baseAddress!, w: sc.w, h: sc.h, rb: sc.w), gx: Double(sc.w) / 2, gy: Double(sc.h) / 2, gr: sc.gr)
        }
        if got == sc.token { ok += 1 } else if got != nil { wrong += 1 }
    }
    let ms = Date().timeIntervalSince(t0) / Double(n) * 1000
    print(String(format: "  stress %.1f: %d/%d read, %d wrong, %.0f ms each", stress, ok, n, wrong, ms))
    check(wrong == 0, "never reads a wrong token")
    return ok
}

// 2. reading
check(run(60, stress: 1.0) >= 56, "reads normal pictures")
check(run(40, stress: 1.7) >= 32, "reads hard pictures")

// 3. pictures without a code: nothing
var falseReads = 0
for s in 0..<40 {
    var rng = LCG(s: UInt64(s) &+ 999)
    let W = 720, H = 960
    let gray = CGColorSpaceCreateDeviceGray()
    let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W, space: gray,
                        bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    ctx.setFillColor(gray: rng.next(), alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    for _ in 0..<80 {
        ctx.setFillColor(gray: rng.next(), alpha: 1)
        let r = rng.range(5, 150)
        let rect = CGRect(x: rng.range(0, Double(W)) - r, y: rng.range(0, Double(H)) - r, width: 2 * r, height: 2 * r * rng.range(0.3, 1))
        if rng.next() < 0.5 { ctx.fillEllipse(in: rect) } else { ctx.fill(rect) }
    }
    let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
    if RingCode.decode(RingCode.Gray(p: UnsafePointer(p), w: W, h: H, rb: W), gx: 360, gy: 480, gr: 250) != nil { falseReads += 1 }
}
check(falseReads == 0, "no codes found in random pictures (\(falseReads))")

// 4. a sample picture for a person to look at
if let img = RingCode.image(0x12_3456_789A_BCDE, pixels: 600) {
    print("  drew a \(img.width)x\(img.height) code")
}
exit(failed ? 1 : 0)
