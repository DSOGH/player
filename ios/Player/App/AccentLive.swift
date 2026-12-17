import Combine
import SwiftUI
import UIKit

/// The highlight color the whole app draws with right now. Kept outside any actor so every view can read it
/// while drawing (Theme.accent); AccentLive is what changes it.
enum AccentStore {
    static var color: Color = AccentChoice.current.fixed.map(AccentLive.color) ?? AccentLive.color(AccentChoice.red.fixed!)
}

/// Moves the highlight color: a slow rainbow (RGB), or the color of the album that's playing (Album),
/// gliding from one to the next. Views that use the accent observe this, so they redraw as it moves.
@MainActor
final class AccentLive: ObservableObject {
    typealias RGB = (r: Double, g: Double, b: Double)

    static let shared = AccentLive()

    @Published private(set) var color: Color = AccentStore.color

    private var mode: AccentChoice = .red
    private var rgb: RGB = AccentChoice.red.fixed!
    private var timer: Timer?
    private var hue: Double = 0
    private var fade: (from: RGB, to: RGB, start: Double, length: Double)?
    private var art: (id: String, image: UIImage)?
    private var artColor: (id: String, rgb: RGB)?
    private var subs = Set<AnyCancellable>()
    private var awake = true

    private init() {
        Settings.shared.$accent
            .removeDuplicates()
            .sink { [weak self] choice in
                // (this runs before the setting is saved, so the new value is passed along)
                DispatchQueue.main.async { self?.apply(choice) }
            }
            .store(in: &subs)
        let nc = NotificationCenter.default
        nc.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in
                self?.awake = false
                self?.stopTimer()
            }
            .store(in: &subs)
        nc.publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                self.awake = true
                self.apply(self.mode)
            }
            .store(in: &subs)
    }

    nonisolated static func color(_ c: RGB) -> Color { Color(red: c.r, green: c.g, blue: c.b) }

    /// the color for this setting, starting now
    func apply(_ choice: AccentChoice) {
        mode = choice
        switch choice {
        case .rgb:
            // pick up the rainbow from wherever the color is now
            hue = Self.hsb(rgb).h
            startTimer()
        case .album:
            if let a = art { albumArt(a.image, id: a.id) } else { glide(to: AccentChoice.red.fixed!, over: 0.5) }
        default:
            glide(to: choice.fixed!, over: 0.35)
        }
    }

    /// the playing song's artwork arrived (the player calls this for every new song)
    func albumArt(_ image: UIImage, id: String) {
        art = (id, image)
        guard mode == .album else { return }
        if let c = artColor, c.id == id {
            glide(to: c.rgb, over: 0.9)
            return
        }
        Task {
            let picked = await Task.detached(priority: .utility) { Self.signature(of: image) }.value
            guard self.art?.id == id else { return }
            let c = picked ?? AccentChoice.red.fixed!
            self.artColor = (id, c)
            if self.mode == .album { self.glide(to: c, over: 0.9) }
        }
    }

    // MARK: - moving

    private func glide(to target: RGB, over seconds: Double) {
        fade = (rgb, target, CACurrentMediaTime(), seconds)
        startTimer()
    }

    private func startTimer() {
        guard awake, timer == nil else { return }
        // 15 steps a second: smooth to the eye, and light on the battery
        let t = Timer(timeInterval: 1 / 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.step() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func step() {
        if let f = fade {
            let x = min(1, (CACurrentMediaTime() - f.start) / max(0.05, f.length))
            let e = x * x * (3 - 2 * x)
            set((f.from.r + (f.to.r - f.from.r) * e, f.from.g + (f.to.g - f.from.g) * e, f.from.b + (f.to.b - f.from.b) * e))
            if x >= 1 { fade = nil }
        } else if mode == .rgb {
            // once round the rainbow every 14 seconds
            hue = (hue + 1 / (15 * 14)).truncatingRemainder(dividingBy: 1)
            set(Self.rgb(h: hue, s: 0.78, b: 1))
        }
        if fade == nil, mode != .rgb { stopTimer() }
    }

    private func set(_ c: RGB) {
        rgb = c
        let col = Self.color(c)
        AccentStore.color = col
        color = col
    }

    // MARK: - colors

    /// The album's most colorful strong color, brightened so it reads well on the dark background.
    /// nil for black-and-white artwork.
    nonisolated static func signature(of image: UIImage) -> RGB? {
        let side = 24
        guard let cg = image.cgImage else { return nil }
        var px = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &px, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        // weigh colors by how vivid they are, in 12 hue buckets; the heaviest bucket wins
        var weight = [Double](repeating: 0, count: 12)
        var sums = [RGB](repeating: (0, 0, 0), count: 12)
        var total = 0.0
        for i in stride(from: 0, to: px.count, by: 4) {
            let c: RGB = (Double(px[i]) / 255, Double(px[i + 1]) / 255, Double(px[i + 2]) / 255)
            let h = hsb(c)
            guard h.b > 0.18 else { continue }
            let w = h.s * h.s * (0.4 + h.b)
            total += 1
            guard h.s > 0.22 else { continue }
            let k = min(11, Int(h.h * 12))
            weight[k] += w
            sums[k].r += c.r * w
            sums[k].g += c.g * w
            sums[k].b += c.b * w
        }
        guard let best = weight.indices.max(by: { weight[$0] < weight[$1] }), weight[best] > max(0.6, total * 0.012) else { return nil }
        let w = weight[best]
        let avg: RGB = (sums[best].r / w, sums[best].g / w, sums[best].b / w)
        let h = hsb(avg)
        return rgb(h: h.h, s: min(0.92, max(0.5, h.s * 1.1)), b: max(0.82, h.b))
    }

    nonisolated static func hsb(_ c: RGB) -> (h: Double, s: Double, b: Double) {
        let mx = max(c.r, c.g, c.b), mn = min(c.r, c.g, c.b), d = mx - mn
        var h = 0.0
        if d > 0 {
            if mx == c.r { h = ((c.g - c.b) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == c.g { h = (c.b - c.r) / d + 2 }
            else { h = (c.r - c.g) / d + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        return (h, mx == 0 ? 0 : d / mx, mx)
    }

    nonisolated static func rgb(h: Double, s: Double, b: Double) -> RGB {
        let i = Int(h * 6) % 6, f = h * 6 - floor(h * 6)
        let p = b * (1 - s), q = b * (1 - f * s), t = b * (1 - (1 - f) * s)
        switch i {
        case 0: return (b, t, p)
        case 1: return (q, b, p)
        case 2: return (p, b, t)
        case 3: return (p, q, b)
        case 4: return (t, p, b)
        default: return (b, p, q)
        }
    }
}
