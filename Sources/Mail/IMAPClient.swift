import Foundation
import Network

enum MailError: LocalizedError {
    case connection(String)
    case server(String)
    case login(String)
    case noTrash
    case folderChanged
    case missingSecret
    case outlook(String)

    var errorDescription: String? {
        switch self {
        case .connection(let detail): return "Keine Verbindung zum Postfach. \(detail)"
        case .server(let detail): return "Der Mailserver meldet: \(detail)"
        case .login(let detail):
            return "Die Anmeldung wurde abgelehnt. Prüfe Adresse und Passwort. Viele Anbieter verlangen ein App-Passwort und einen freigeschalteten IMAP-Zugriff. (\(detail))"
        case .noTrash: return "In diesem Postfach wurde kein Papierkorb gefunden. Es wurde nichts gelöscht."
        case .folderChanged: return "Der Ordner hat sich auf dem Server verändert. Lade das Postfach neu. Es wurde nichts gelöscht."
        case .missingSecret: return "Die Zugangsdaten fehlen. Entferne das Postfach und füge es erneut hinzu."
        case .outlook(let detail): return "Die Microsoft-Anmeldung ist fehlgeschlagen. \(detail)"
        }
    }
}

enum MailLogin {
    case password(user: String, password: String)
    case oauth(user: String, token: String)
}

/// Sorgt dafür, dass eine Continuation genau einmal fortgesetzt wird.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// Schlanker IMAP-Client über TLS. Eine Instanz steht für genau eine Verbindung,
/// Befehle werden nacheinander ausgeführt.
actor IMAPClient {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "app.cleanse.imap")
    private var buffer: [UInt8] = []
    private var cursor = 0
    private var tagNumber = 0
    private var capabilities: Set<String> = []

    init(host: String, port: UInt16) {
        connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? 993,
            using: .tls
        )
    }

    // MARK: Verbindung

    func open(_ login: MailLogin) async throws {
        try await connect()
        _ = try await readResponse()
        try await loadCapabilities()
        switch login {
        case .password(let user, let password):
            do {
                if capabilities.contains("AUTH=PLAIN") {
                    let token = Data("\0\(user)\0\(password)".utf8).base64EncodedString()
                    _ = try await command("AUTHENTICATE PLAIN", answers: [token])
                } else {
                    let unsafe = (user + password).unicodeScalars.contains { !$0.isASCII || $0.value < 32 }
                    guard !unsafe else { throw MailError.server("Sonderzeichen im Passwort werden nicht unterstützt.") }
                    _ = try await command("LOGIN \(IMAPParser.quote(user)) \(IMAPParser.quote(password))")
                }
            } catch MailError.server(let detail) {
                throw MailError.login(detail)
            }
        case .oauth(let user, let token):
            let text = "user=\(user)\u{01}auth=Bearer \(token)\u{01}\u{01}"
            do {
                // Bei einem Fehler schickt der Server Details und erwartet eine leere Antwort.
                _ = try await command("AUTHENTICATE XOAUTH2", answers: [Data(text.utf8).base64EncodedString(), ""])
            } catch MailError.server(let detail) {
                throw MailError.outlook(detail)
            }
        }
        try await loadCapabilities()
    }

    func close() {
        connection.cancel()
    }

    private func connect() async throws {
        let once = Once()
        let connection = self.connection
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { continuation.resume() }
                case .failed(let error), .waiting(let error):
                    if once.claim() {
                        continuation.resume(throwing: MailError.connection(error.localizedDescription))
                        connection.cancel()
                    }
                case .cancelled:
                    if once.claim() { continuation.resume(throwing: MailError.connection("Zeitüberschreitung.")) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 20) {
                if once.claim() {
                    continuation.resume(throwing: MailError.connection("Zeitüberschreitung."))
                    connection.cancel()
                }
            }
        }
    }

    private func send(_ text: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(text.utf8), completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: MailError.connection(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    private func receiveMore() async throws {
        let connection = self.connection
        // Bricht die Verbindung ab, wenn der Server zu lange schweigt.
        let timeout = DispatchWorkItem { connection.cancel() }
        queue.asyncAfter(deadline: .now() + 60, execute: timeout)
        defer { timeout.cancel() }
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 131_072) { data, _, _, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else {
                    let detail = error?.localizedDescription ?? "Der Server hat die Verbindung beendet."
                    continuation.resume(throwing: MailError.connection(detail))
                }
            }
        }
        if cursor > 0 {
            buffer.removeFirst(cursor)
            cursor = 0
        }
        buffer.append(contentsOf: data)
    }

    private func readLine() async throws -> [UInt8] {
        var checked = 0
        while true {
            var i = cursor + checked
            while i + 1 < buffer.count {
                if buffer[i] == 13 && buffer[i + 1] == 10 {
                    let line = Array(buffer[cursor..<i])
                    cursor = i + 2
                    return line
                }
                i += 1
            }
            checked = max(0, buffer.count - cursor - 1)
            guard checked < 50_000_000 else { throw MailError.server("Antwort zu groß.") }
            try await receiveMore()
        }
    }

    private func readBytes(_ count: Int) async throws -> Data {
        guard count >= 0, count < 50_000_000 else { throw MailError.server("Antwort zu groß.") }
        while buffer.count - cursor < count { try await receiveMore() }
        let data = Data(buffer[cursor..<(cursor + count)])
        cursor += count
        return data
    }

    private func readResponse() async throws -> IMAPResponse {
        var response = IMAPResponse()
        while true {
            let line = try await readLine()
            response.text += String(decoding: line, as: UTF8.self)
            guard let length = IMAPParser.literalLength(line) else { return response }
            response.literals.append(try await readBytes(length))
        }
    }

    private func command(_ text: String, answers: [String] = []) async throws -> [IMAPResponse] {
        tagNumber += 1
        let tag = "C\(tagNumber)"
        var answers = answers
        var responses: [IMAPResponse] = []
        try await send("\(tag) \(text)\r\n")
        while true {
            let response = try await readResponse()
            if response.text.hasPrefix("+") {
                try await send((answers.isEmpty ? "" : answers.removeFirst()) + "\r\n")
            } else if response.text.hasPrefix(tag + " ") {
                let status = String(response.text.dropFirst(tag.count + 1))
                if status.uppercased().hasPrefix("OK") { return responses }
                throw MailError.server(status)
            } else {
                responses.append(response)
            }
        }
    }

    private func loadCapabilities() async throws {
        let lines = try await command("CAPABILITY").map { $0.text.uppercased() }
        capabilities = Set(lines.filter { $0.hasPrefix("* CAPABILITY") }.flatMap { $0.components(separatedBy: " ") })
    }

    // MARK: Postfach

    func folders() async throws -> [IMAPFolder] {
        try await command("LIST \"\" \"*\"").compactMap(IMAPParser.folder)
    }

    /// Öffnet einen Ordner und liefert dessen Gültigkeitsnummer. Nur solange sie gleich bleibt,
    /// verweisen gespeicherte UIDs auf dieselben E-Mails.
    private func select(_ folder: String, readOnly: Bool) async throws -> UInt32 {
        let responses = try await command("\(readOnly ? "EXAMINE" : "SELECT") \(IMAPParser.quote(folder))")
        for response in responses {
            if let value = IMAPParser.capture(#"UIDVALIDITY (\d+)"#, in: response.text), let number = UInt32(value[0]) {
                return number
            }
        }
        return 0
    }

    func fetch(
        folder: String,
        limit: Int,
        progress: @Sendable (Double) async -> Void
    ) async throws -> (validity: UInt32, items: [IMAPFetchItem]) {
        let validity = try await select(folder, readOnly: true)
        var uids = IMAPParser.searchResult(try await command("UID SEARCH UNDELETED")).sorted(by: >)
        if limit > 0 { uids = Array(uids.prefix(limit)) }
        let fields = "FROM SUBJECT LIST-UNSUBSCRIBE LIST-UNSUBSCRIBE-POST LIST-ID PRECEDENCE X-SPAM-FLAG"
        var items: [IMAPFetchItem] = []
        for start in stride(from: 0, to: uids.count, by: 200) {
            try Task.checkCancellation()
            let chunk = uids[start..<min(start + 200, uids.count)]
            let set = chunk.map(String.init).joined(separator: ",")
            let responses = try await command(
                "UID FETCH \(set) (UID RFC822.SIZE INTERNALDATE BODY.PEEK[HEADER.FIELDS (\(fields))])"
            )
            items += responses.compactMap(IMAPParser.fetchItem)
            await progress(Double(start + chunk.count) / Double(uids.count))
        }
        return (validity, items)
    }

    /// Verschiebt E-Mails in den Papierkorb des Postfachs.
    func moveToTrash(folder: String, validity: UInt32, uids: [UInt32], trash: String) async throws {
        guard try await select(folder, readOnly: false) == validity else { throw MailError.folderChanged }
        for start in stride(from: 0, to: uids.count, by: 200) {
            let set = uids[start..<min(start + 200, uids.count)].map(String.init).joined(separator: ",")
            if capabilities.contains("MOVE") {
                _ = try await command("UID MOVE \(set) \(IMAPParser.quote(trash))")
            } else {
                _ = try await command("UID COPY \(set) \(IMAPParser.quote(trash))")
                _ = try await command("UID STORE \(set) +FLAGS.SILENT (\\Deleted)")
                // Ohne UIDPLUS würde EXPUNGE auch fremde Markierungen löschen, daher nur markieren.
                if capabilities.contains("UIDPLUS") {
                    _ = try await command("UID EXPUNGE \(set)")
                }
            }
        }
    }
}
