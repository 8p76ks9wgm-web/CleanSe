import SwiftUI

struct MailHomeView: View {
    @EnvironmentObject private var mail: MailStore
    @State private var showAdd = false

    var body: some View {
        NavigationStack {
            Group {
                if mail.accounts.isEmpty {
                    ContentUnavailableView {
                        Label("Postfach verbinden", systemImage: "envelope.badge")
                    } description: {
                        Text("Outlook, Gmail, WEB.DE, GMX, iCloud und weitere. Deine Zugangsdaten bleiben im Schlüsselbund dieses iPhones.")
                    } actions: {
                        Button("Postfach hinzufügen") { showAdd = true }
                            .buttonStyle(PrimaryButtonStyle())
                            .frame(maxWidth: 280)
                    }
                } else {
                    overview
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .screenBackground()
            .navigationTitle("E-Mail")
            .toolbar {
                Button { showAdd = true } label: {
                    Image(systemName: "plus").accessibilityLabel("Postfach hinzufügen")
                }
            }
            .sheet(isPresented: $showAdd) { AddAccountView() }
            .errorAlert($mail.error)
        }
    }

    private var overview: some View {
        ScrollView {
            VStack(spacing: 16) {
                statusCard
                if !mail.messages.isEmpty {
                    NavigationLink { SenderListView() } label: {
                        Label("Empfänger-Liste", systemImage: "person.crop.rectangle.stack")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    categories
                    Text("Gelöschte E-Mails landen im Papierkorb deines Postfachs. Dort kannst du sie wiederherstellen oder endgültig entfernen.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .refreshable { await mail.refresh() }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            if mail.isLoading {
                Text(mail.status).font(.headline)
                ProgressView(value: mail.progress)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(mail.lastSync == nil ? "Bereit zum Prüfen" : "\(mail.messages.count) E-Mails geprüft")
                        .font(.title2.bold())
                    Text(mail.accounts.map(\.email).joined(separator: ", "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Button(mail.lastSync == nil ? "Postfach prüfen" : "Neu laden") {
                    Task { await mail.refresh() }
                }
                .buttonStyle(SoftButtonStyle())
            }
        }
        .card()
    }

    private var categories: some View {
        let groups = Dictionary(grouping: mail.messages, by: \.category)
        return VStack(spacing: 18) {
            ForEach(MailCategory.allCases) { category in
                let mails = groups[category] ?? []
                if !mails.isEmpty {
                    NavigationLink { MailListView(scope: .category(category)) } label: {
                        FeatureRow(
                            icon: category.icon,
                            title: category.title,
                            subtitle: mails.reduce(Int64(0)) { $0 + $1.size }.fileSizeText,
                            color: category == .spam ? Theme.danger : nil,
                            trailing: "\(mails.count)"
                        )
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .card()
    }
}

struct SenderListView: View {
    @EnvironmentObject private var mail: MailStore
    @State private var search = ""

    var body: some View {
        let senders = mail.senders().filter {
            search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.address.localizedCaseInsensitiveContains(search)
        }
        List(senders) { sender in
            NavigationLink {
                MailListView(scope: .sender(address: sender.address, name: sender.name))
            } label: {
                HStack(spacing: 12) {
                    Text(sender.name.prefix(1).uppercased())
                        .font(.headline)
                        .foregroundStyle(.tint)
                        .frame(width: 40, height: 40)
                        .background(Theme.track, in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sender.name).font(.headline).lineLimit(1)
                        Text(sender.address).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if sender.canUnsubscribe {
                            Text("Abmelden möglich").font(.caption.weight(.semibold)).foregroundStyle(.tint)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(sender.count)").font(.headline).monospacedDigit()
                        Text(sender.bytes.fileSizeText).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .listRowBackground(Theme.card)
        }
        .screenBackground()
        .searchable(text: $search, prompt: "Name oder Adresse")
        .overlay {
            if senders.isEmpty { ContentUnavailableView("Keine Absender", systemImage: "tray") }
        }
        .navigationTitle("Empfänger-Liste")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct MailListView: View {
    enum Scope {
        case category(MailCategory)
        case sender(address: String, name: String)
    }

    let scope: Scope
    @EnvironmentObject private var mail: MailStore
    @State private var selected: Set<String> = []
    @State private var askDelete = false
    @State private var askUnsubscribe = false
    @State private var isBusy = false
    @State private var report: UnsubscribeReport?
    @State private var error: String?

    private var title: String {
        switch scope {
        case .category(let category): return category.title
        case .sender(_, let name): return name
        }
    }

    private var isSpam: Bool {
        if case .category(.spam) = scope { return true }
        return false
    }

    private var messages: [MailMessage] {
        mail.messages.filter { message in
            switch scope {
            case .category(let category): return message.category == category
            case .sender(let address, _): return message.senderAddress == address
            }
        }
    }

    var body: some View {
        let messages = self.messages
        let canUnsubscribe = messages.contains { selected.contains($0.id) && $0.unsubscribe.isAvailable }
        List(messages) { message in
            Button {
                Haptics.tap()
                if selected.remove(message.id) == nil { selected.insert(message.id) }
            } label: {
                MailRow(message: message, isSelected: selected.contains(message.id))
            }
            .buttonStyle(.plain)
            .listRowBackground(Theme.card)
        }
        .screenBackground()
        .overlay {
            if messages.isEmpty { ContentUnavailableView("Alles aufgeräumt", systemImage: "checkmark.seal") }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !messages.isEmpty {
                Button(selected.count == messages.count ? "Keine" : "Alle auswählen") {
                    selected = selected.count == messages.count ? [] : Set(messages.map(\.id))
                }
            }
        }
        .safeAreaInset(edge: .bottom) { actionBar(canUnsubscribe: canUnsubscribe) }
        .confirmationDialog("\(selected.count) E-Mails löschen?", isPresented: $askDelete, titleVisibility: .visible) {
            Button("In den Papierkorb verschieben", role: .destructive, action: delete)
        } message: {
            Text("Die E-Mails werden direkt in deinem Postfach verschoben, also auch auf allen anderen Geräten.")
        }
        .confirmationDialog("Von diesen Absendern abmelden?", isPresented: $askUnsubscribe, titleVisibility: .visible) {
            Button("Abmelden", action: unsubscribe)
        } message: {
            Text(isSpam
                ? "Vorsicht bei Spam: Wer sich abmeldet, bestätigt dem Absender, dass die Adresse aktiv ist. Meist ist Löschen besser."
                : "Der Absender wird benachrichtigt, dass du keine weiteren E-Mails möchtest.")
        }
        .sheet(item: $report) { UnsubscribeReportView(report: $0) }
        .errorAlert($error)
    }

    private func actionBar(canUnsubscribe: Bool) -> some View {
        HStack(spacing: 12) {
            Button("Abmelden") { askUnsubscribe = true }
                .buttonStyle(SoftButtonStyle())
                .disabled(!canUnsubscribe || isBusy)
            Button { askDelete = true } label: {
                if isBusy {
                    ProgressView()
                } else {
                    Text(selected.isEmpty ? "Löschen" : "\(selected.count) löschen")
                }
            }
            .buttonStyle(DangerButtonStyle())
            .disabled(selected.isEmpty || isBusy)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func delete() {
        let ids = selected
        isBusy = true
        Task {
            do { try await mail.delete(ids) } catch { self.error = error.localizedDescription }
            let remaining = Set(mail.messages.map(\.id))
            selected = selected.intersection(remaining)
            isBusy = false
        }
    }

    private func unsubscribe() {
        let ids = selected
        isBusy = true
        Task {
            report = await mail.unsubscribe(ids)
            isBusy = false
        }
    }
}

struct MailRow: View {
    let message: MailMessage
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            SelectionMark(isOn: isSelected)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(message.senderName).font(.headline).lineLimit(1)
                    Spacer()
                    Text(message.date, format: .dateTime.day().month().year(.twoDigits))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(message.subject).font(.subheadline).lineLimit(2)
                Text(message.size.fileSizeText).font(.caption).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }
}

struct UnsubscribeReportView: View {
    let report: UnsubscribeReport
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                if !report.done.isEmpty {
                    Section("Abgemeldet") {
                        ForEach(report.done, id: \.self) { Label($0, systemImage: "checkmark.circle") }
                    }
                }
                if !report.manual.isEmpty {
                    Section {
                        ForEach(report.manual) { entry in
                            Button { openURL(entry.url) } label: {
                                VStack(alignment: .leading) {
                                    Text(entry.sender)
                                    Text(entry.url.scheme == "mailto" ? "Abmelde-Mail öffnen" : entry.url.host ?? "Seite öffnen")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    } header: {
                        Text("Noch ein Schritt")
                    } footer: {
                        Text("Diese Absender verlangen eine Bestätigung auf ihrer Seite oder per E-Mail. Gib dort keine Passwörter ein.")
                    }
                }
                if !report.unavailable.isEmpty {
                    Section("Bieten keine Abmeldung an") {
                        ForEach(report.unavailable, id: \.self) { Text($0) }
                    }
                }
            }
            .navigationTitle("Abmelden")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
            }
        }
    }
}

struct AddAccountView: View {
    @EnvironmentObject private var mail: MailStore
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var provider: MailProvider = .webde
    @State private var email = ""
    @State private var password = ""
    @State private var host = ""
    @State private var isBusy = false
    @State private var error: String?
    @State private var auth = OutlookAuth()

    private var isComplete: Bool {
        guard email.contains("@") else { return false }
        if provider == .outlook { return !settings.outlookClientID.isEmpty }
        return !password.isEmpty && (provider != .other || !host.isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Anbieter", selection: $provider) {
                        ForEach(MailProvider.allCases) { Text($0.title).tag($0) }
                    }
                } footer: {
                    Text(provider.hint)
                }
                Section {
                    TextField("E-Mail-Adresse", text: $email)
                        .keyboardType(.emailAddress)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if provider == .outlook {
                        TextField("Client-ID", text: $settings.outlookClientID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        SecureField("Passwort oder App-Passwort", text: $password)
                            .textContentType(.password)
                    }
                    if provider == .other {
                        TextField("IMAP-Server, z. B. imap.anbieter.de", text: $host)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
                Section {
                    Button(action: connect) {
                        if isBusy {
                            ProgressView().frame(maxWidth: .infinity)
                        } else {
                            Text(provider == .outlook ? "Bei Microsoft anmelden" : "Verbinden").frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(!isComplete || isBusy)
                }
            }
            .screenBackground()
            .navigationTitle("Postfach hinzufügen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Abbrechen") { dismiss() } }
            }
            .interactiveDismissDisabled(isBusy)
            .errorAlert($error)
        }
    }

    private func connect() {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let server = provider == .other ? host.trimmingCharacters(in: .whitespacesAndNewlines) : provider.host
        let account = MailAccount(provider: provider, email: address, host: server)
        isBusy = true
        Task {
            do {
                var secret = password
                if provider == .outlook {
                    let clientID = settings.outlookClientID.trimmingCharacters(in: .whitespacesAndNewlines)
                    secret = try await auth.signIn(clientID: clientID, email: address)
                } else if provider == .gmail || provider == .icloud {
                    // Google und Apple zeigen App-Passwörter mit Leerzeichen an.
                    secret = password.replacingOccurrences(of: " ", with: "")
                }
                try await mail.add(account, secret: secret)
                dismiss()
                await mail.refresh()
            } catch {
                self.error = error.localizedDescription
            }
            isBusy = false
        }
    }
}
