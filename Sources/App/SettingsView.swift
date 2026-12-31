import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var mail: MailStore
    @State private var ownCache: Int64 = 0
    @State private var askReset = false
    @State private var showAddAccount = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Darstellung") {
                    Picker("Erscheinungsbild", selection: $settings.appearance) {
                        ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Akzentfarbe", selection: $settings.accent) {
                        ForEach(AccentChoice.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Haptisches Feedback", isOn: $settings.haptics)
                }
                photoSection
                mailSection
                Section {
                    Toggle("Vor dem Löschen sichern", isOn: $settings.contactBackup)
                } header: {
                    Text("Kontakte")
                } footer: {
                    Text("Sicherungen liegen in der Dateien-App unter Auf meinem iPhone, CleanSe.")
                }
                Section("CleanSe") {
                    Button("Eigenen Cache leeren (\(ownCache.fileSizeText))") {
                        OwnCache.clear()
                        ownCache = OwnCache.size()
                        Haptics.success()
                    }
                    Button("iOS-Berechtigungen öffnen") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    LabeledContent("Version", value: "1.0.0")
                }
            }
            .screenBackground()
            .navigationTitle("Einstellungen")
            .onAppear { ownCache = OwnCache.size() }
            .sheet(isPresented: $showAddAccount) { AddAccountView() }
            .confirmationDialog("Wisch-Entscheidungen zurücksetzen?", isPresented: $askReset, titleVisibility: .visible) {
                Button("Zurücksetzen", role: .destructive) { KeptStore.reset() }
            } message: {
                Text("Behaltene Fotos erscheinen dann wieder beim Wischen. Es wird nichts gelöscht.")
            }
        }
    }

    private var photoSection: some View {
        Section {
            Picker("Duplikat-Erkennung", selection: $settings.strictness) {
                ForEach(Strictness.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Videos einbeziehen", isOn: $settings.scanVideos)
            Toggle("Kopien vorauswählen", isOn: $settings.preselect)
            Toggle("Favoriten beim Wischen überspringen", isOn: $settings.skipFavorites)
            Button("Wisch-Entscheidungen zurücksetzen") { askReset = true }
        } header: {
            Text("Fotos und Videos")
        } footer: {
            Text("Vorausgewählt werden nur nahezu identische Aufnahmen. Die beste Version bleibt immer abgewählt.")
        }
    }

    private var mailSection: some View {
        Section {
            ForEach(mail.accounts) { account in
                VStack(alignment: .leading) {
                    Text(account.email)
                    Text(account.provider.title).font(.caption).foregroundStyle(.secondary)
                }
            }
            .onDelete { offsets in
                let selected = offsets.map { mail.accounts[$0] }
                for account in selected { mail.remove(account) }
            }
            Button("Postfach hinzufügen") { showAddAccount = true }
            Picker("E-Mails pro Ordner", selection: $settings.mailLimit) {
                Text("500").tag(500)
                Text("1.000").tag(1000)
                Text("5.000").tag(5000)
                Text("Alle").tag(0)
            }
            Toggle("Spam-Ordner einbeziehen", isOn: $settings.scanJunk)
            VStack(alignment: .leading, spacing: 4) {
                Text("Outlook Client-ID")
                TextField("Aus dem Microsoft-Portal", text: $settings.outlookClientID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.footnote.monospaced())
            }
        } header: {
            Text("E-Mail")
        } footer: {
            Text("Postfach nach links wischen, um es aus CleanSe zu entfernen. Die Client-ID brauchst du nur für Outlook, Hotmail und Live.")
        }
    }
}

enum OwnCache {
    private static var folders: [URL] {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask) + [FileManager.default.temporaryDirectory]
    }

    static func size() -> Int64 {
        var sum: Int64 = 0
        for folder in folders {
            guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { continue }
            for case let url as URL in walker {
                sum += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            }
        }
        return sum
    }

    static func clear() {
        URLCache.shared.removeAllCachedResponses()
        for folder in folders {
            let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            items.forEach { try? FileManager.default.removeItem(at: $0) }
        }
    }
}
