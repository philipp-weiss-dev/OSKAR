import Compression
import Foundation

/// Kleines ZIP: genug, um Office-, OpenDocument- und EPUB-Dateien zu lesen und Office-Dateien zu schreiben.
/// Arbeitet nur im Speicher – beim Lesen landet nichts auf der Festplatte.
struct ZipReader {
    struct Entry { let name: String; let method: Int; let packed: Int; let size: Int; let offset: Int }
    /// Mehr entpackt OSKAR aus einem einzelnen Eintrag nicht (Schutz vor „Zip-Bomben“).
    static let maxEntry = 60_000_000
    let entries: [Entry]
    private let data: Data

    init?(_ raw: Data) {
        let d = Data(raw) // Indizes ab 0
        guard d.count > 22 else { return nil }
        func u16(_ i: Int) -> Int { Int(d[i]) | Int(d[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        // Verzeichnisende von hinten suchen (dahinter kann ein Kommentar stehen)
        var end = d.count - 22
        let stop = max(0, end - 65_536)
        while end >= stop, u32(end) != 0x0605_4b50 { end -= 1 }
        guard end >= stop else { return nil }
        var p = u32(end + 16), list: [Entry] = []
        for _ in 0..<u16(end + 10) {
            guard p + 46 <= d.count, u32(p) == 0x0201_4b50 else { break }
            let n = u16(p + 28), next = p + 46 + n + u16(p + 30) + u16(p + 32)
            guard next <= d.count else { break }
            let name = String(decoding: d[(p + 46)..<(p + 46 + n)], as: UTF8.self)
            if u16(p + 8) & 1 == 0 { // verschlüsselte Einträge auslassen
                list.append(Entry(name: name, method: u16(p + 10), packed: u32(p + 20), size: u32(p + 24), offset: u32(p + 42)))
            }
            p = next
        }
        data = d
        entries = list
    }

    func read(_ name: String) -> Data? { entries.first { $0.name == name }.flatMap(read) }

    func read(_ e: Entry) -> Data? {
        let o = e.offset
        guard e.size <= Self.maxEntry, o + 30 <= data.count else { return nil }
        let start = o + 30 + (Int(data[o + 26]) | Int(data[o + 27]) << 8) + (Int(data[o + 28]) | Int(data[o + 29]) << 8)
        guard start + e.packed <= data.count else { return nil }
        let body = data.subdata(in: start..<(start + e.packed))
        if e.method == 0 { return body }
        guard e.method == 8 else { return nil }
        guard e.size > 0 else { return Data() }
        var out = Data(count: e.size)
        let n = out.withUnsafeMutableBytes { o in
            body.withUnsafeBytes { i -> Int in
                guard let op = o.bindMemory(to: UInt8.self).baseAddress, let ip = i.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(op, e.size, ip, body.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n == e.size ? out : nil
    }
}

/// Schreibt unkomprimiert – das versteht jedes Programm, und die Dateien sind klein.
struct ZipWriter {
    private var body = Data(), directory = Data(), count = 0

    private static let table: [UInt32] = (0..<256).map { i in
        (0..<8).reduce(UInt32(i)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }
    static func crc(_ d: Data) -> UInt32 { ~d.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) } }

    mutating func add(_ name: String, _ text: String) { add(name, Data(text.utf8)) }
    mutating func add(_ name: String, _ data: Data) {
        let n = Data(name.utf8), offset = body.count
        // Version 2.0, Namen in UTF-8, unkomprimiert, Datum 1.1.1980
        var head = Data()
        head.le16(20); head.le16(0x0800); head.le16(0); head.le16(0); head.le16(0x21)
        head.le32(Self.crc(data)); head.le32(UInt32(data.count)); head.le32(UInt32(data.count))
        head.le16(n.count); head.le16(0)
        body.le32(0x0403_4b50); body += head; body += n; body += data
        directory.le32(0x0201_4b50); directory.le16(20); directory += head
        directory.le16(0); directory.le16(0); directory.le16(0); directory.le32(0); directory.le32(UInt32(offset))
        directory += n
        count += 1
    }

    var data: Data {
        var d = body + directory
        d.le32(0x0605_4b50); d.le16(0); d.le16(0); d.le16(count); d.le16(count)
        d.le32(UInt32(directory.count)); d.le32(UInt32(body.count)); d.le16(0)
        return d
    }
}

private extension Data {
    mutating func le16(_ v: Int) { append(UInt8(v & 0xFF)); append(UInt8(v >> 8 & 0xFF)) }
    mutating func le32(_ v: UInt32) { le16(Int(v & 0xFFFF)); le16(Int(v >> 16)) }
}
