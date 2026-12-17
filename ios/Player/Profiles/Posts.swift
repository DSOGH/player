import CryptoKit
import Foundation
import UIKit

/// A post on your profile: words, a photo, and a song with the part of it that plays (the sound clip)
struct ProfilePost: Codable, Identifiable, Hashable {
    var id: String
    var at: Double               // ms
    var text: String?
    var song: SharedSong?        // song.at = where the clip starts
    var clip: Double?            // how long the clip plays (s)
    var thumb: String?           // a tiny picture inside the message, shown until the real one loads
    var pu: String?              // the photo, encrypted, on the relay (kept there a few hours)
    var pk: String?              // its key
    var ratio: Double?           // width / height

    var clipLength: Double { clip ?? 15 }
    var hasPhoto: Bool { thumb != nil || pu != nil }
}

/// Post photos: kept on the phone, sent to friends encrypted, with a tiny preview inside the message
enum PostPhotos {
    static let dir: URL = {
        let u = FileManager.appSupport.appendingPathComponent("postphotos", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    static func url(_ postId: String) -> URL { dir.appendingPathComponent("\(postId).jpg") }

    static func image(_ postId: String) -> UIImage? {
        UIImage(contentsOfFile: url(postId).path)
    }

    static func save(_ data: Data, for postId: String) {
        try? data.write(to: url(postId), options: .atomic)
    }

    static func delete(_ postId: String) {
        try? FileManager.default.removeItem(at: url(postId))
    }

    /// the picture to send: at most 1440 px, as a JPEG
    static func prepare(_ img: UIImage) -> (full: Data, thumb: String?, ratio: Double)? {
        // drawing it again also stands it upright
        let up = PhotoCropper.fit(img, max: 1440)
        let full = up
        guard let jpeg = full.jpegData(compressionQuality: 0.78) else { return nil }
        let small = PhotoCropper.fit(up, max: 48)
        let thumb = small.jpegData(compressionQuality: 0.35)?.base64EncodedString()
        let r = Double(max(1, full.size.width) / max(1, full.size.height))
        return (jpeg, (thumb?.count ?? 9999) < 1800 ? thumb : nil, r)
    }

    static func decodeThumb(_ b64: String?) -> UIImage? {
        b64.flatMap { Data(base64Encoded: $0) }.flatMap(UIImage.init(data:))
    }

    static func seal(_ data: Data) -> (box: Data, key: String)? {
        let key = SymmetricKey(size: .bits256)
        guard let box = try? AES.GCM.seal(data, using: key).combined else { return nil }
        return (box, Codec.b64u(key.withUnsafeBytes { Data($0) }))
    }

    static func open(_ box: Data, key: String) -> Data? {
        guard let raw = Codec.unb64u(key), let sealed = try? AES.GCM.SealedBox(combined: box) else { return nil }
        return try? AES.GCM.open(sealed, using: SymmetricKey(data: raw))
    }
}
