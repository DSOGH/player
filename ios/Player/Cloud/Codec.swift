import Compression
import CryptoKit
import Foundation

/// Small encoders shared with the Player website, so both read and write the same data.
enum Codec {
    // MARK: ids

    /// The website's string hash (cyrb53), used for its song ids: "px" + hash(serverId + ":" + ratingKey)
    static func webHash(_ s: String) -> String {
        var h1: UInt32 = 0xdeadbeef, h2: UInt32 = 0x41c6ce57
        for ch in s.utf16 {
            h1 = (h1 ^ UInt32(ch)) &* 2654435761
            h2 = (h2 ^ UInt32(ch)) &* 1597334677
        }
        h1 = ((h1 ^ (h1 >> 16)) &* 2246822507) ^ ((h2 ^ (h2 >> 13)) &* 3266489909)
        h2 = ((h2 ^ (h2 >> 16)) &* 2246822507) ^ ((h1 ^ (h1 >> 13)) &* 3266489909)
        let v = (UInt64(h2 & 2097151) << 32) + UInt64(h1)
        return String(v, radix: 36)
    }

    static func webTrackId(server: String, key: String) -> String { "px" + webHash(server + ":" + key) }

    /// like Math.random().toString(36).slice(2, 2 + n)
    static func randomBase36(_ n: Int) -> String {
        let chars = Array("0123456789abcdefghijklmnopqrstuvwxyz")
        return String((0..<n).map { _ in chars[Int.random(in: 0..<chars.count)] })
    }

    // MARK: base64

    static func b64u(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func unb64u(_ s: String) -> Data? {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t)
    }

    static func randomBytes(_ n: Int) -> Data {
        var g = SystemRandomNumberGenerator()
        return Data((0..<n).map { _ in UInt8.random(in: 0...255, using: &g) })
    }

    static func sha256Hex(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: gzip (the same bytes a browser's CompressionStream('gzip') makes and reads)

    static func gzip(_ input: Data) -> Data? {
        let cap = input.count + input.count / 10 + 1024
        var out = Data(count: cap)
        let n = out.withUnsafeMutableBytes { dst -> Int in
            input.withUnsafeBytes { src -> Int in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(d, cap, s, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n > 0 || input.isEmpty else { return nil }
        var g = Data([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff])
        g.append(out.prefix(n))
        var crc = crc32(input).littleEndian
        var size = UInt32(truncatingIfNeeded: input.count).littleEndian
        g.append(Data(bytes: &crc, count: 4))
        g.append(Data(bytes: &size, count: 4))
        return g
    }

    static func gunzip(_ g: Data) -> Data? {
        let b = [UInt8](g)
        guard b.count > 18, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else { return nil }
        let flags = b[3]
        var i = 10
        if flags & 4 != 0 { // FEXTRA
            guard i + 2 <= b.count else { return nil }
            i += 2 + Int(b[i]) + Int(b[i + 1]) << 8
        }
        if flags & 8 != 0 { while i < b.count, b[i] != 0 { i += 1 }; i += 1 } // FNAME
        if flags & 16 != 0 { while i < b.count, b[i] != 0 { i += 1 }; i += 1 } // FCOMMENT
        if flags & 2 != 0 { i += 2 } // FHCRC
        guard i < b.count - 8 else { return nil }
        let isize = Int(b[b.count - 4]) | Int(b[b.count - 3]) << 8 | Int(b[b.count - 2]) << 16 | Int(b[b.count - 1]) << 24
        let body = Array(b[i..<(b.count - 8)])
        // ISIZE is the size mod 4 GB; it's a good guess, with room to grow if it's wrong
        var cap = max(isize, body.count * 4, 1024)
        for _ in 0..<4 {
            var out = [UInt8](repeating: 0, count: cap)
            let n = compression_decode_buffer(&out, cap, body, body.count, nil, COMPRESSION_ZLIB)
            if n > 0 && n < cap { return Data(out.prefix(n)) }
            if n == cap && n == isize { return Data(out) }
            cap *= 4
        }
        return nil
    }

    private static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xffffffff
        for byte in d { c = crcTable[Int((c ^ UInt32(byte)) & 0xff)] ^ (c >> 8) }
        return c ^ 0xffffffff
    }
}

/// Plain JSON in and out (the cloud data is shared with the website, which may add fields we don't know:
/// those are kept as they are).
typealias JSONDict = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func dict(_ k: String) -> JSONDict? { self[k] as? JSONDict }
    func double(_ k: String) -> Double? {
        if let d = self[k] as? Double { return d }
        if let i = self[k] as? Int { return Double(i) }
        if let n = self[k] as? NSNumber { return n.doubleValue }
        return nil
    }
    func string(_ k: String) -> String? { self[k] as? String }
    func strings(_ k: String) -> [String] { (self[k] as? [Any])?.compactMap { $0 as? String } ?? [] }
    func dicts(_ k: String) -> [JSONDict] { (self[k] as? [Any])?.compactMap { $0 as? JSONDict } ?? [] }
}

enum JSONTools {
    static func parse(_ d: Data) -> JSONDict? { (try? JSONSerialization.jsonObject(with: d)) as? JSONDict }
    static func data(_ o: Any) -> Data? {
        guard JSONSerialization.isValidJSONObject(o) else { return nil }
        return try? JSONSerialization.data(withJSONObject: o)
    }
    /// a Codable value as a JSON dictionary
    static func dict<T: Encodable>(_ v: T) -> JSONDict? {
        guard let d = try? JSONEncoder().encode(v) else { return nil }
        return parse(d)
    }
    static func decode<T: Decodable>(_ t: T.Type, _ o: Any?) -> T? {
        guard let o, let d = data(o) else { return nil }
        return try? JSONDecoder().decode(t, from: d)
    }
}
