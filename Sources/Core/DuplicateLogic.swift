import Foundation

/// Wie großzügig Aufnahmen als Duplikat gelten.
enum Strictness: String, CaseIterable, Identifiable {
    case exact, similar, loose

    var id: String { rawValue }
    var title: String {
        switch self {
        case .exact: return "Nur gleiche"
        case .similar: return "Auch ähnliche"
        case .loose: return "Großzügig"
        }
    }
    /// Erlaubte abweichende Bits (von 128), Farbabstand und Zeitabstand in Sekunden.
    var limits: (bits: Int, color: Int, seconds: Double) {
        switch self {
        case .exact: return (2, 4, .infinity)
        case .similar: return (12, 14, 3_600)
        case .loose: return (20, 24, 86_400)
        }
    }
}

/// Kompakter visueller Fingerabdruck eines Fotos oder Videos.
struct Fingerprint: Codable {
    var horizontal: UInt64
    var vertical: UInt64
    var red: UInt8
    var green: UInt8
    var blue: UInt8
    var width: Int
    var height: Int
    var duration: Double
    var created: Double
    /// Nur bei strukturlosen Bildern gefüllt, dort reicht der Bildvergleich nicht.
    var fileSize: Int64?

    /// Einfarbige Bilder haben fast keine Kanten und sähen sonst alle gleich aus.
    var isFlat: Bool { horizontal.nonzeroBitCount + vertical.nonzeroBitCount < 12 }
}

enum DuplicateLogic {
    enum Match { case none, similar, same }

    static func compare(_ a: Fingerprint, _ b: Fingerprint, _ strictness: Strictness) -> Match {
        let limits = strictness.limits
        let bits = (a.horizontal ^ b.horizontal).nonzeroBitCount + (a.vertical ^ b.vertical).nonzeroBitCount
        guard bits <= limits.bits else { return .none }
        guard abs(a.duration - b.duration) < 0.5 else { return .none }

        let ratioA = Double(a.width) / Double(max(1, a.height))
        let ratioB = Double(b.width) / Double(max(1, b.height))
        guard abs(ratioA - ratioB) < 0.03 else { return .none }

        let color = max(
            abs(Int(a.red) - Int(b.red)),
            abs(Int(a.green) - Int(b.green)),
            abs(Int(a.blue) - Int(b.blue))
        )
        if a.isFlat || b.isFlat {
            guard let sizeA = a.fileSize, let sizeB = b.fileSize, sizeA > 0 else { return .none }
            return sizeA == sizeB && a.width == b.width && a.height == b.height && color <= 4 ? .same : .none
        }
        if bits <= 2 && color <= 4 { return .same }
        if color <= limits.color && abs(a.created - b.created) <= limits.seconds { return .similar }
        return .none
    }

    struct Group {
        var indices: [Int]
        var isSame: Bool
    }

    /// Jede Gruppe wird nur mit ihrem ersten Bild verglichen, damit keine langen Ketten
    /// aus jeweils leicht verschiedenen Bildern entstehen.
    static func groups(
        _ prints: [Fingerprint],
        strictness: Strictness,
        isCancelled: () -> Bool = { false }
    ) -> [Group] {
        var used = [Bool](repeating: false, count: prints.count)
        var result: [Group] = []
        for i in prints.indices where !used[i] {
            if i % 200 == 0 && isCancelled() { return [] }
            var members = [i]
            var isSame = true
            for j in (i + 1)..<max(i + 1, prints.count) where !used[j] {
                switch compare(prints[i], prints[j], strictness) {
                case .none: continue
                case .similar: isSame = false
                case .same: break
                }
                members.append(j)
                used[j] = true
            }
            if members.count > 1 { result.append(Group(indices: members, isSame: isSame)) }
        }
        return result
    }

    /// Berechnet den Fingerabdruck aus einem 9 x 9 großen RGBA-Bild (324 Bytes).
    static func hashes(rgba: [UInt8]) -> (h: UInt64, v: UInt64, r: UInt8, g: UInt8, b: UInt8) {
        precondition(rgba.count == 324)
        var gray = [Int](repeating: 0, count: 81)
        var sum = (r: 0, g: 0, b: 0)
        for i in 0..<81 {
            let r = Int(rgba[i * 4]), g = Int(rgba[i * 4 + 1]), b = Int(rgba[i * 4 + 2])
            gray[i] = (r * 299 + g * 587 + b * 114) / 1000
            sum.r += r
            sum.g += g
            sum.b += b
        }
        var h: UInt64 = 0
        var v: UInt64 = 0
        for y in 0..<8 {
            for x in 0..<8 {
                let here = gray[y * 9 + x]
                // Abstand von 2 gegen Bildrauschen und Kompressionsreste
                h = (h << 1) | (here > gray[y * 9 + x + 1] + 2 ? 1 : 0)
                v = (v << 1) | (here > gray[(y + 1) * 9 + x] + 2 ? 1 : 0)
            }
        }
        return (h, v, UInt8(sum.r / 81), UInt8(sum.g / 81), UInt8(sum.b / 81))
    }
}
