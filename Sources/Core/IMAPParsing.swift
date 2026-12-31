import Foundation

/// Eine vollständige Serverantwort: Text plus eingebettete Datenblöcke (Literale).
struct IMAPResponse {
    var text = ""
    var literals: [Data] = []
}

struct IMAPFolder: Hashable {
    /// Name genau so, wie der Server ihn kennt.
    let name: String
    let attributes: Set<String>

    var displayName: String { IMAPParser.decodeUTF7(name) }
    private var leaf: String {
        displayName.components(separatedBy: CharacterSet(charactersIn: "/.")).last?.lowercased() ?? ""
    }
    var isTrash: Bool {
        attributes.contains("\\trash") || [
            "trash", "papierkorb", "gelöscht", "gelöschte elemente", "gelöschte objekte", "deleted",
            "deleted items", "deleted messages", "bin"
        ].contains(leaf)
    }
    var isJunk: Bool {
        attributes.contains("\\junk") || ["spam", "junk", "junk-e-mail", "junk e-mail", "junk email", "spamverdacht", "bulk mail"].contains(leaf)
    }
}

struct IMAPFetchItem {
    let uid: UInt32
    let size: Int64
    let date: Date
    let headers: [String: String]
}

enum IMAPParser {
    static func capture(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return nil }
        let source = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: source.length)) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            let range = match.range(at: index)
            return range.location == NSNotFound ? "" : source.substring(with: range)
        }
    }

    /// Länge des Datenblocks, wenn die Zeile mit `{123}` endet.
    static func literalLength(_ line: [UInt8]) -> Int? {
        guard line.last == UInt8(ascii: "}"), let open = line.lastIndex(of: UInt8(ascii: "{")) else { return nil }
        let digits = line[(open + 1)..<(line.count - 1)].filter { $0 != UInt8(ascii: "+") }
        return Int(String(decoding: digits, as: UTF8.self))
    }

    static func folder(_ response: IMAPResponse) -> IMAPFolder? {
        guard let parts = capture(#"^\* LIST \(([^)]*)\) (?:"(?:\\.|[^"\\])*"|NIL) (.+)$"#, in: response.text) else { return nil }
        let attributes = Set(parts[0].lowercased().components(separatedBy: " ").filter { !$0.isEmpty })
        var name = parts[1]
        if let literal = response.literals.first {
            name = String(decoding: literal, as: UTF8.self)
        } else if name.hasPrefix("\""), name.hasSuffix("\""), name.count >= 2 {
            name = unescape(String(name.dropFirst().dropLast()))
        }
        return attributes.contains("\\noselect") ? nil : IMAPFolder(name: name, attributes: attributes)
    }

    static func quote(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func unescape(_ text: String) -> String {
        var result = ""
        var escaped = false
        for character in text {
            if character == "\\" && !escaped {
                escaped = true
            } else {
                result.append(character)
                escaped = false
            }
        }
        return result
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d-MMM-yyyy HH:mm:ss Z"
        return formatter
    }()

    static func fetchItem(_ response: IMAPResponse) -> IMAPFetchItem? {
        let text = response.text
        guard text.range(of: #"^\* \d+ FETCH "#, options: [.regularExpression, .caseInsensitive]) != nil,
              let uid = capture(#"[( ]UID (\d+)"#, in: text).flatMap({ UInt32($0[0]) })
        else { return nil }
        let size = capture(#"RFC822\.SIZE (\d+)"#, in: text).flatMap { Int64($0[0]) } ?? 0
        let date = capture(#"INTERNALDATE "([^"]+)""#, in: text)
            .flatMap { dateFormatter.date(from: $0[0].trimmingCharacters(in: .whitespaces)) } ?? .distantPast
        return IMAPFetchItem(uid: uid, size: size, date: date, headers: MIMEHeader.parse(response.literals.first ?? Data()))
    }

    static func searchResult(_ responses: [IMAPResponse]) -> [UInt32] {
        responses.flatMap { response -> [UInt32] in
            guard response.text.uppercased().hasPrefix("* SEARCH") else { return [] }
            return response.text.components(separatedBy: " ").compactMap { UInt32($0) }
        }
    }

    /// Ordnernamen nutzen eine eigene UTF-7-Variante, z. B. `Gel&APY-scht` für "Gelöscht".
    static func decodeUTF7(_ text: String) -> String {
        var result = ""
        var rest = Substring(text)
        while let start = rest.firstIndex(of: "&") {
            result += rest[..<start]
            let after = rest.index(after: start)
            guard let end = rest[after...].firstIndex(of: "-") else { return result + rest[start...] }
            let code = String(rest[after..<end])
            if code.isEmpty {
                result += "&"
            } else {
                var base64 = code.replacingOccurrences(of: ",", with: "/")
                base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
                let data = Data(base64Encoded: base64) ?? Data()
                result += String(data: data, encoding: .utf16BigEndian) ?? ""
            }
            rest = rest[rest.index(after: end)...]
        }
        return result + rest
    }
}
