import Foundation

enum MailCategory: String, CaseIterable, Identifiable {
    case spam, promotion, newsletter, social, notification, personal

    var id: String { rawValue }
    var title: String {
        switch self {
        case .spam: return "Spam"
        case .promotion: return "Werbung"
        case .newsletter: return "Newsletter"
        case .social: return "Soziale Netzwerke"
        case .notification: return "Bestellungen und Hinweise"
        case .personal: return "Persönlich und Sonstiges"
        }
    }
    var icon: String {
        switch self {
        case .spam: return "exclamationmark.shield"
        case .promotion: return "tag"
        case .newsletter: return "newspaper"
        case .social: return "bubble.left.and.bubble.right"
        case .notification: return "bell"
        case .personal: return "person"
        }
    }
}

struct MailMessage: Identifiable, Hashable {
    let accountID: String
    let folder: String
    let uid: UInt32
    let senderName: String
    let senderAddress: String
    let subject: String
    let date: Date
    let size: Int64
    let category: MailCategory
    let unsubscribe: UnsubscribeInfo

    var id: String { "\(accountID)|\(folder)|\(uid)" }
}

struct UnsubscribeInfo: Hashable {
    var web: URL?
    var mail: URL?
    /// Abmelden mit einem einzigen Aufruf nach RFC 8058.
    var oneClick = false
    var isAvailable: Bool { web != nil || mail != nil }

    static func parse(list: String?, post: String?) -> UnsubscribeInfo {
        var info = UnsubscribeInfo()
        guard let list else { return info }
        for part in list.components(separatedBy: "<").dropFirst() {
            guard let end = part.firstIndex(of: ">") else { continue }
            let link = part[..<end].filter { !$0.isWhitespace }
            guard let url = URL(string: String(link)), let scheme = url.scheme?.lowercased() else { continue }
            if scheme == "https", info.web == nil { info.web = url }
            if scheme == "mailto", info.mail == nil { info.mail = url }
        }
        let wantsPost = post?.lowercased().contains("list-unsubscribe=one-click") ?? false
        info.oneClick = wantsPost && info.web != nil
        return info
    }
}

enum MIMEHeader {
    /// Zerlegt einen Kopfzeilenblock. Mehrzeilige Felder werden zusammengefügt.
    static func parse(_ data: Data) -> [String: String] {
        let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        let text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n ", with: " ")
            .replacingOccurrences(of: "\n\t", with: " ")
        var fields: [String: String] = [:]
        for line in text.components(separatedBy: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if fields[name] == nil { fields[name] = value }
        }
        return fields
    }

    private static let encodedWord = try! NSRegularExpression(
        pattern: #"=\?([^?*\s]+)(?:\*[^?]*)?\?([bBqQ])\?([^?]*)\?="#
    )

    /// Dekodiert Kopfzeilen wie `=?UTF-8?B?...?=` nach RFC 2047.
    static func decodeWords(_ input: String) -> String {
        let source = input as NSString
        let matches = encodedWord.matches(in: input, range: NSRange(location: 0, length: source.length))
        guard !matches.isEmpty else { return input }

        var output = ""
        var pending = Data()
        var pendingCharset = ""
        var last = 0
        func flush() {
            if !pending.isEmpty { output += string(pending, charset: pendingCharset) }
            pending = Data()
        }
        for match in matches {
            let gap = source.substring(with: NSRange(location: last, length: match.range.location - last))
            let charset = source.substring(with: match.range(at: 1)).lowercased()
            let isAdjacent = last > 0 && gap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            // Direkt aufeinanderfolgende Teile können ein Zeichen in der Mitte trennen.
            if !isAdjacent {
                flush()
                output += gap
            } else if charset != pendingCharset {
                flush()
            }
            pendingCharset = charset
            let body = source.substring(with: match.range(at: 3))
            if source.substring(with: match.range(at: 2)).lowercased() == "b" {
                pending.append(Data(base64Encoded: padded(body), options: .ignoreUnknownCharacters) ?? Data())
            } else {
                pending.append(quotedPrintable(body))
            }
            last = match.range.location + match.range.length
        }
        flush()
        return output + source.substring(from: last)
    }

    private static func padded(_ base64: String) -> String {
        let trimmed = base64.replacingOccurrences(of: "=", with: "")
        return trimmed + String(repeating: "=", count: (4 - trimmed.utf8.count % 4) % 4)
    }

    private static func quotedPrintable(_ text: String) -> Data {
        let bytes = Array(text.utf8)
        var data = Data()
        var i = 0
        while i < bytes.count {
            if bytes[i] == UInt8(ascii: "_") {
                data.append(0x20)
            } else if bytes[i] == UInt8(ascii: "="), i + 2 < bytes.count,
                      let hex = String(bytes: bytes[(i + 1)...(i + 2)], encoding: .ascii),
                      let value = UInt8(hex, radix: 16) {
                data.append(value)
                i += 2
            } else {
                data.append(bytes[i])
            }
            i += 1
        }
        return data
    }

    private static func string(_ data: Data, charset: String) -> String {
        if charset != "utf-8" {
            let encoding = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            if encoding != kCFStringEncodingInvalidId {
                let native = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
                if let text = String(data: data, encoding: native) { return text }
            }
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Trennt `"Name" <adresse>` in Name und Adresse.
    static func sender(_ value: String) -> (name: String, address: String) {
        let quotes = CharacterSet(charactersIn: "\"' ").union(.whitespacesAndNewlines)
        if let open = value.lastIndex(of: "<"), let close = value[open...].firstIndex(of: ">") {
            let address = value[value.index(after: open)..<close].trimmingCharacters(in: .whitespaces).lowercased()
            let name = decodeWords(String(value[..<open])).trimmingCharacters(in: quotes)
            return (name.isEmpty ? address : name, address)
        }
        let address = value.trimmingCharacters(in: quotes).lowercased()
        return (address, address)
    }
}

enum MailClassifier {
    private static let socialDomains = [
        "facebookmail.com", "facebook.com", "instagram.com", "linkedin.com", "xing.com", "twitter.com", "x.com",
        "tiktok.com", "pinterest.com", "snapchat.com", "reddit.com", "redditmail.com", "discord.com", "nextdoor.de"
    ]
    private static let spamWords = [
        "viagra", "casino", "freispiele", "lotterie", "sie haben gewonnen", "you have won",
        "erbschaft", "potenzmittel", "schnell geld verdienen"
    ]
    private static let noticeWords = [
        "rechnung", "bestellung", "bestellbestätigung", "lieferung", "sendung", "versand", "paket", "buchung",
        "ticket", "termin", "passwort", "sicherheitscode", "bestätigungscode", "anmeldung", "invoice", "receipt",
        "order", "shipped", "password", "verification"
    ]
    private static let promotionWords = [
        "%", "rabatt", "angebot", "sale", "gutschein", "aktion", "gratis", "kostenlos", "spare", "sparen",
        "deal", "prozent", "coupon", "black friday", "nur heute", "letzte chance", "exklusiv", "off", "neu im shop"
    ]
    private static let senderHints = [
        "noreply", "no-reply", "no_reply", "donotreply", "do-not-reply", "notification", "benachrichtigung"
    ]

    static func classify(address: String, subject: String, headers: [String: String], isJunk: Bool) -> MailCategory {
        let text = subject.lowercased()
        if isJunk || (headers["x-spam-flag"] ?? "").lowercased().hasPrefix("yes") { return .spam }

        let domain = address.components(separatedBy: "@").last ?? ""
        if socialDomains.contains(where: { domain == $0 || domain.hasSuffix("." + $0) }) { return .social }

        let precedence = (headers["precedence"] ?? "").lowercased()
        let isBulk = headers["list-unsubscribe"] != nil || headers["list-id"] != nil
            || precedence == "bulk" || precedence == "list"
        // Verdächtige Wörter allein reichen nicht, persönliche Mails dürfen nicht im Spam landen.
        if isBulk && contains(text, spamWords) { return .spam }
        if contains(text, noticeWords) && (isBulk || contains(address, senderHints)) { return .notification }
        if isBulk { return contains(text, promotionWords) ? .promotion : .newsletter }
        if contains(address, senderHints) { return .notification }
        return .personal
    }

    /// Kurze Wörter müssen allein stehen, damit "off" nicht in "offen" gefunden wird.
    private static func contains(_ text: String, _ words: [String]) -> Bool {
        let tokens = Set(text.components(separatedBy: CharacterSet.alphanumerics.inverted))
        return words.contains { word in
            word.count <= 5 && word != "%" ? tokens.contains(word) : text.contains(word)
        }
    }
}
