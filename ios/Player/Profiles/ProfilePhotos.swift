import UIKit

/// Profile pictures. Each profile keeps a sharp copy on this phone and a tiny one (a few KB, base64 JPEG)
/// that travels: to friends inside a profile message, and to your other devices in the Plex sync.
enum ProfilePhotos {
    private static let cache = NSCache<NSString, UIImage>()

    private static func fileURL(_ cid: String) -> URL { FileManager.appSupport.appendingPathComponent("photo-\(cid).jpg") }

    /// a profile's picture: the sharp copy if this phone has it, else the small shared one
    static func image(cid: String, small: String?) -> UIImage? {
        guard let small, !small.isEmpty else { return nil }
        let key = "p:\(cid):\(small.count):\(small.suffix(24))" as NSString
        if let i = cache.object(forKey: key) { return i }
        var img = (try? Data(contentsOf: fileURL(cid))).flatMap(UIImage.init(data:))
        if img == nil { img = decode(small) }
        if let img { cache.setObject(img, forKey: key) }
        return img
    }

    /// a friend's small picture
    static func decode(_ b64: String?) -> UIImage? {
        guard let b64, !b64.isEmpty else { return nil }
        let key = "s:\(b64.count):\(b64.suffix(32))" as NSString
        if let i = cache.object(forKey: key) { return i }
        guard let d = Data(base64Encoded: b64), let img = UIImage(data: d) else { return nil }
        cache.setObject(img, forKey: key)
        return img
    }

    /// the middle square of a picture, `side` pixels wide
    static func square(_ img: UIImage, side: CGFloat) -> UIImage {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = true
        let w = img.size.width, h = img.size.height
        guard w > 0, h > 0 else { return img }
        let k = side / min(w, h)
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: f).image { _ in
            img.draw(in: CGRect(x: (side - w * k) / 2, y: (side - h * k) / 2, width: w * k, height: h * k))
        }
    }

    /// small enough for one relay message (under ~1.9 KB of JPEG)
    static func small(_ img: UIImage) -> String? {
        for side in [96.0, 84, 72, 64, 56, 48] {
            let sq = square(img, side: side)
            for q in [0.72, 0.55, 0.4] {
                if let d = sq.jpegData(compressionQuality: q), d.count <= 1900 { return d.base64EncodedString() }
            }
        }
        return nil
    }

    /// keep a new picture for a profile (nil removes it); returns the small shared copy
    static func save(_ img: UIImage?, cid: String) -> String? {
        cache.removeAllObjects()
        guard let img else {
            try? FileManager.default.removeItem(at: fileURL(cid))
            return nil
        }
        let sharp = square(img, side: 480)
        if let d = sharp.jpegData(compressionQuality: 0.85) { try? d.write(to: fileURL(cid), options: .atomic) }
        return small(sharp)
    }

    /// the picture came from another device: drop the sharp copy so the new one shows
    static func forgetSharp(cid: String) {
        cache.removeAllObjects()
        try? FileManager.default.removeItem(at: fileURL(cid))
    }
}
