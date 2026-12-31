import Foundation
import SwiftUI

struct SenderGroup: Identifiable {
    let address: String
    let name: String
    let count: Int
    let bytes: Int64
    let canUnsubscribe: Bool
    var id: String { address }
}

struct UnsubscribeReport: Identifiable {
    struct Manual: Identifiable {
        let sender: String
        let url: URL
        var id: String { sender }
    }
    let id = UUID()
    var done: [String] = []
    var manual: [Manual] = []
    var unavailable: [String] = []
}

@MainActor
final class MailStore: ObservableObject {
    @Published private(set) var accounts: [MailAccount] = []
    @Published private(set) var messages: [MailMessage] = []
    @Published private(set) var isLoading = false
    @Published private(set) var progress = 0.0
    @Published private(set) var status = ""
    @Published private(set) var lastSync: Date?
    @Published var error: String?

    private struct AccountState {
        var validity: [String: UInt32] = [:]
        var trash: String?
    }
    private var states: [String: AccountState] = [:]
    private static let storageKey = "mailAccounts"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let stored = try? JSONDecoder().decode([MailAccount].self, from: data) {
            accounts = stored
        }
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(accounts), forKey: Self.storageKey)
    }

    // MARK: Konten

    /// Prüft die Zugangsdaten am Server und speichert das Konto erst danach.
    func add(_ account: MailAccount, secret: String) async throws {
        guard Keychain.set(secret, for: account.id) else {
            throw MailError.server("Der Schlüsselbund ist nicht verfügbar.")
        }
        do {
            let client = try await connect(account)
            await client.close()
        } catch {
            Keychain.remove(account.id)
            throw error
        }
        accounts.append(account)
        save()
    }

    func remove(_ account: MailAccount) {
        Keychain.remove(account.id)
        accounts.removeAll { $0.id == account.id }
        messages.removeAll { $0.accountID == account.id }
        states[account.id] = nil
        save()
    }

    private func connect(_ account: MailAccount) async throws -> IMAPClient {
        let login: MailLogin
        if account.provider == .outlook {
            let token = try await OutlookAuth.accessToken(
                accountID: account.id,
                clientID: AppSettings.shared.outlookClientID.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            login = .oauth(user: account.email, token: token)
        } else {
            guard let password = Keychain.get(account.id) else { throw MailError.missingSecret }
            login = .password(user: account.email, password: password)
        }
        let client = IMAPClient(host: account.host, port: account.port)
        do {
            try await client.open(login)
        } catch {
            await client.close()
            throw error
        }
        return client
    }

    // MARK: Laden

    func refresh() async {
        guard !isLoading, !accounts.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        let limit = AppSettings.shared.mailLimit
        let scanJunk = AppSettings.shared.scanJunk
        for account in accounts {
            progress = 0
            status = "\(account.email) wird geladen"
            do {
                let client = try await connect(account)
                do {
                    try await load(account, client: client, limit: limit, scanJunk: scanJunk)
                } catch {
                    await client.close()
                    throw error
                }
                await client.close()
            } catch {
                self.error = "\(account.email): \(error.localizedDescription)"
            }
        }
        lastSync = Date()
    }

    private func load(_ account: MailAccount, client: IMAPClient, limit: Int, scanJunk: Bool) async throws {
        let folders = try await client.folders()
        var state = AccountState()
        state.trash = (folders.first { $0.attributes.contains("\\trash") } ?? folders.first(where: \.isTrash))?.name
        var targets: [(name: String, isJunk: Bool)] = [("INBOX", false)]
        if scanJunk, let junk = folders.first(where: \.isJunk) { targets.append((junk.name, true)) }

        var loaded: [MailMessage] = []
        for (index, target) in targets.enumerated() {
            let share = 1 / Double(targets.count)
            let result = try await client.fetch(folder: target.name, limit: limit) { value in
                await self.setProgress((Double(index) + value) * share)
            }
            state.validity[target.name] = result.validity
            loaded += result.items.map { item in
                Self.message(item, accountID: account.id, folder: target.name, isJunk: target.isJunk)
            }
        }
        states[account.id] = state
        messages.removeAll { $0.accountID == account.id }
        messages = (messages + loaded).sorted { $0.date > $1.date }
    }

    private func setProgress(_ value: Double) { progress = value }

    private static func message(_ item: IMAPFetchItem, accountID: String, folder: String, isJunk: Bool) -> MailMessage {
        let sender = MIMEHeader.sender(item.headers["from"] ?? "")
        let subject = MIMEHeader.decodeWords(item.headers["subject"] ?? "")
        return MailMessage(
            accountID: accountID, folder: folder, uid: item.uid,
            senderName: sender.name.isEmpty ? "Unbekannt" : sender.name,
            senderAddress: sender.address,
            subject: subject.isEmpty ? "(Kein Betreff)" : subject,
            date: item.date, size: item.size,
            category: MailClassifier.classify(
                address: sender.address, subject: subject, headers: item.headers, isJunk: isJunk
            ),
            unsubscribe: UnsubscribeInfo.parse(
                list: item.headers["list-unsubscribe"], post: item.headers["list-unsubscribe-post"]
            )
        )
    }

    // MARK: Auswertung

    func senders() -> [SenderGroup] {
        Dictionary(grouping: messages, by: \.senderAddress).map { address, mails in
            SenderGroup(
                address: address,
                name: mails[0].senderName,
                count: mails.count,
                bytes: mails.reduce(Int64(0)) { $0 + $1.size },
                canUnsubscribe: mails.contains { $0.unsubscribe.isAvailable }
            )
        }
        .sorted { ($0.count, $1.name) > ($1.count, $0.name) }
    }

    // MARK: Aktionen

    func delete(_ ids: Set<String>) async throws {
        let targets = messages.filter { ids.contains($0.id) }
        for (accountID, mails) in Dictionary(grouping: targets, by: \.accountID) {
            guard let account = accounts.first(where: { $0.id == accountID }), let state = states[accountID] else { continue }
            guard let trash = state.trash else { throw MailError.noTrash }
            let client = try await connect(account)
            do {
                for (folder, group) in Dictionary(grouping: mails, by: \.folder) {
                    guard let validity = state.validity[folder] else { throw MailError.folderChanged }
                    try await client.moveToTrash(folder: folder, validity: validity, uids: group.map(\.uid), trash: trash)
                    // Sofort nachführen, damit bei einem späteren Fehler die Liste stimmt.
                    let gone = Set(group.map(\.id))
                    messages.removeAll { gone.contains($0.id) }
                    AppSettings.shared.record(items: group.count, bytes: 0)
                }
            } catch {
                await client.close()
                throw error
            }
            await client.close()
        }
    }

    /// Meldet je Absender einmal ab. Was sich nicht automatisch erledigen lässt, kommt als Link zurück.
    func unsubscribe(_ ids: Set<String>) async -> UnsubscribeReport {
        var report = UnsubscribeReport()
        let targets = messages.filter { ids.contains($0.id) }
        for (_, mails) in Dictionary(grouping: targets, by: \.senderAddress) {
            let name = mails[0].senderName
            let options = mails.map(\.unsubscribe).filter(\.isAvailable)
            guard let info = options.first(where: \.oneClick) ?? options.first else {
                report.unavailable.append(name)
                continue
            }
            if info.oneClick, let url = info.web, await Self.oneClick(url) {
                report.done.append(name)
            } else if let url = info.web ?? info.mail {
                report.manual.append(.init(sender: name, url: url))
            }
        }
        return report
    }

    private static func oneClick(_ url: URL) async -> Bool {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("List-Unsubscribe=One-Click".utf8)
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return false }
        return (200..<300).contains(http.statusCode)
    }
}
