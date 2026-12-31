import Contacts
import SwiftUI

struct ContactGroup: Identifiable {
    let id: String
    let contacts: [CNContact]
}

enum ContactService {
    private static var keys: [CNKeyDescriptor] {
        [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactVCardSerialization.descriptorForRequiredKeys(),
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactPostalAddressesKey as CNKeyDescriptor,
            CNContactUrlAddressesKey as CNKeyDescriptor,
            CNContactSocialProfilesKey as CNKeyDescriptor,
            CNContactInstantMessageAddressesKey as CNKeyDescriptor,
            CNContactRelationsKey as CNKeyDescriptor,
            CNContactDatesKey as CNKeyDescriptor,
            CNContactBirthdayKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactJobTitleKey as CNKeyDescriptor,
            CNContactDepartmentNameKey as CNKeyDescriptor,
            CNContactNicknameKey as CNKeyDescriptor,
            CNContactImageDataKey as CNKeyDescriptor
        ]
    }

    static func requestAccess() async -> Bool {
        (try? await CNContactStore().requestAccess(for: .contacts)) ?? false
    }

    static func name(_ contact: CNContact) -> String {
        CNContactFormatter.string(from: contact, style: .fullName) ?? contact.organizationName
    }

    static func load() async throws -> (duplicates: [ContactGroup], empty: [CNContact]) {
        var contacts: [CNContact] = []
        let request = CNContactFetchRequest(keysToFetch: keys)
        request.sortOrder = .userDefault
        try CNContactStore().enumerateContacts(with: request) { contact, _ in contacts.append(contact) }

        let found = ContactLogic.groups(contacts.map { contact in
            ContactKey(
                id: contact.identifier,
                name: name(contact),
                phones: contact.phoneNumbers.map(\.value.stringValue),
                emails: contact.emailAddresses.map { $0.value as String }
            )
        })
        let groups = found.map { indices -> ContactGroup in
            // Der Eintrag mit den meisten Angaben steht vorn und bleibt erhalten.
            let members = indices.map { contacts[$0] }.sorted { richness($0) > richness($1) }
            return ContactGroup(id: members[0].identifier, contacts: members)
        }
        let empty = contacts.filter {
            $0.phoneNumbers.isEmpty && $0.emailAddresses.isEmpty && $0.postalAddresses.isEmpty
                && $0.urlAddresses.isEmpty && $0.birthday == nil
        }
        return (groups, empty)
    }

    private static func richness(_ contact: CNContact) -> Int {
        var points = contact.phoneNumbers.count + contact.emailAddresses.count + contact.postalAddresses.count
        if contact.imageData != nil { points += 2 }
        if contact.birthday != nil { points += 1 }
        if !contact.organizationName.isEmpty { points += 1 }
        return points
    }

    /// Schreibt eine vCard-Sicherung in den CleanSe-Ordner der Dateien-App.
    private static func backup(_ contacts: [CNContact]) throws {
        let data = try CNContactVCardSerialization.data(with: contacts)
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kontakt-Sicherungen", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss-SSS"
        let file = folder.appendingPathComponent("Kontakte_\(formatter.string(from: Date())).vcf")
        try data.write(to: file, options: .atomic)
    }

    static func delete(_ contacts: [CNContact], backup wantsBackup: Bool) async throws {
        if wantsBackup { try backup(contacts) }
        let request = CNSaveRequest()
        for contact in contacts {
            if let copy = contact.mutableCopy() as? CNMutableContact { request.delete(copy) }
        }
        try CNContactStore().execute(request)
    }

    /// Ergänzt den ersten Kontakt um alles, was nur in den anderen steht, und löscht diese.
    static func merge(_ contacts: [CNContact], backup wantsBackup: Bool) async throws {
        guard contacts.count > 1, let target = contacts[0].mutableCopy() as? CNMutableContact else { return }
        if wantsBackup { try backup(contacts) }

        var phones = Set(target.phoneNumbers.map { phoneKey($0.value.stringValue) })
        var emails = Set(target.emailAddresses.map { ($0.value as String).lowercased() })
        var links = Set(target.urlAddresses.map { $0.value as String })
        let request = CNSaveRequest()

        for other in contacts.dropFirst() {
            for phone in other.phoneNumbers where phones.insert(phoneKey(phone.value.stringValue)).inserted {
                target.phoneNumbers.append(CNLabeledValue(label: phone.label, value: phone.value))
            }
            for email in other.emailAddresses where emails.insert((email.value as String).lowercased()).inserted {
                target.emailAddresses.append(CNLabeledValue(label: email.label, value: email.value))
            }
            for link in other.urlAddresses where links.insert(link.value as String).inserted {
                target.urlAddresses.append(CNLabeledValue(label: link.label, value: link.value))
            }
            for entry in other.postalAddresses where !target.postalAddresses.contains(where: { $0.value == entry.value }) {
                target.postalAddresses.append(CNLabeledValue(label: entry.label, value: entry.value))
            }
            for entry in other.socialProfiles where !target.socialProfiles.contains(where: { $0.value == entry.value }) {
                target.socialProfiles.append(CNLabeledValue(label: entry.label, value: entry.value))
            }
            for entry in other.instantMessageAddresses
            where !target.instantMessageAddresses.contains(where: { $0.value == entry.value }) {
                target.instantMessageAddresses.append(CNLabeledValue(label: entry.label, value: entry.value))
            }
            for entry in other.contactRelations where !target.contactRelations.contains(where: { $0.value == entry.value }) {
                target.contactRelations.append(CNLabeledValue(label: entry.label, value: entry.value))
            }
            for entry in other.dates where !target.dates.contains(where: { $0.value == entry.value }) {
                target.dates.append(CNLabeledValue(label: entry.label, value: entry.value))
            }
            if target.givenName.isEmpty && target.familyName.isEmpty {
                target.givenName = other.givenName
                target.familyName = other.familyName
            }
            if target.organizationName.isEmpty { target.organizationName = other.organizationName }
            if target.jobTitle.isEmpty { target.jobTitle = other.jobTitle }
            if target.departmentName.isEmpty { target.departmentName = other.departmentName }
            if target.nickname.isEmpty { target.nickname = other.nickname }
            if target.birthday == nil { target.birthday = other.birthday }
            if target.imageData == nil { target.imageData = other.imageData }
            if let copy = other.mutableCopy() as? CNMutableContact { request.delete(copy) }
        }
        request.update(target)
        try CNContactStore().execute(request)
    }

    private static func phoneKey(_ phone: String) -> String {
        ContactLogic.normalizedPhone(phone) ?? phone
    }
}

struct ContactsView: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var groups: [ContactGroup] = []
    @State private var empty: [CNContact] = []
    @State private var selected: Set<String> = []
    @State private var isLoading = true
    @State private var denied = false
    @State private var isBusy = false
    @State private var askDelete = false
    @State private var merging: ContactGroup?
    @State private var error: String?

    var body: some View {
        Group {
            if denied {
                ContentUnavailableView {
                    Label("Kein Zugriff auf Kontakte", systemImage: "person.crop.circle.badge.exclamationmark")
                } description: {
                    Text("Erlaube CleanSe in den iOS-Einstellungen den Zugriff auf alle Kontakte.")
                } actions: {
                    Button("Einstellungen öffnen") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
            } else if isLoading {
                ProgressView("Kontakte werden verglichen")
            } else if groups.isEmpty && empty.isEmpty {
                ContentUnavailableView("Deine Kontakte sind aufgeräumt", systemImage: "checkmark.seal")
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenBackground()
        .navigationTitle("Kontakte")
        .navigationBarTitleDisplayMode(.inline)
        .errorAlert($error)
        .task { await load() }
    }

    private var list: some View {
        List {
            ForEach(groups) { group in
                Section {
                    ForEach(group.contacts, id: \.identifier) { contact in row(contact) }
                    Button("Zusammenführen", systemImage: "arrow.triangle.merge") { merging = group }
                        .disabled(isBusy)
                } footer: {
                    if group.contacts.allSatisfy({ selected.contains($0.identifier) }) {
                        Text("Alle Einträge ausgewählt, der Kontakt geht verloren.").foregroundStyle(Theme.danger)
                    }
                }
                .listRowBackground(Theme.card)
            }
            if !empty.isEmpty {
                Section("Ohne Nummer, E-Mail und Adresse") {
                    ForEach(empty, id: \.identifier) { contact in row(contact) }
                }
                .listRowBackground(Theme.card)
            }
        }
        .safeAreaInset(edge: .bottom) {
            DeleteBar(
                title: "\(selected.count) Kontakte löschen",
                isBusy: isBusy,
                isEnabled: !selected.isEmpty
            ) { askDelete = true }
        }
        .confirmationDialog("\(selected.count) Kontakte löschen?", isPresented: $askDelete, titleVisibility: .visible) {
            Button("Löschen", role: .destructive, action: deleteSelected)
        } message: {
            Text(warning)
        }
        .alert(
            "Kontakte zusammenführen?",
            isPresented: Binding(get: { merging != nil }, set: { if !$0 { merging = nil } }),
            presenting: merging
        ) { group in
            Button("Zusammenführen") { merge(group) }
            Button("Abbrechen", role: .cancel) {}
        } message: { _ in
            Text("Der oberste Eintrag bleibt und bekommt alle fehlenden Angaben. Notizen der anderen Einträge kann iOS nicht übertragen, sie gehen verloren. \(warning)")
        }
    }

    private var warning: String {
        settings.contactBackup
            ? "Vorher wird eine Sicherung (ohne Notizen und Fotos) in der Dateien-App abgelegt."
            : "Das lässt sich nicht rückgängig machen. Die Sicherung ist in den Einstellungen ausgeschaltet."
    }

    private func row(_ contact: CNContact) -> some View {
        Button {
            Haptics.tap()
            if selected.remove(contact.identifier) == nil { selected.insert(contact.identifier) }
        } label: {
            HStack(spacing: 12) {
                SelectionMark(isOn: selected.contains(contact.identifier))
                VStack(alignment: .leading, spacing: 2) {
                    let name = ContactService.name(contact)
                    Text(name.isEmpty ? "Ohne Namen" : name).font(.headline)
                    let details = contact.phoneNumbers.map(\.value.stringValue) + contact.emailAddresses.map { $0.value as String }
                    if !details.isEmpty {
                        Text(details.joined(separator: "\n")).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func load() async {
        guard await ContactService.requestAccess() else {
            denied = true
            return
        }
        do {
            let result = try await ContactService.load()
            groups = result.duplicates
            let grouped = Set(result.duplicates.flatMap(\.contacts).map(\.identifier))
            empty = result.empty.filter { !grouped.contains($0.identifier) }
        } catch {
            self.error = error.localizedDescription
        }
        selected = []
        isLoading = false
    }

    private func deleteSelected() {
        let all = groups.flatMap(\.contacts) + empty
        let targets = all.filter { selected.contains($0.identifier) }
        run(count: targets.count) { try await ContactService.delete(targets, backup: settings.contactBackup) }
    }

    private func merge(_ group: ContactGroup) {
        run(count: group.contacts.count - 1) {
            try await ContactService.merge(group.contacts, backup: settings.contactBackup)
        }
    }

    private func run(count: Int, _ work: @escaping () async throws -> Void) {
        isBusy = true
        Task {
            do {
                try await work()
                settings.record(items: count, bytes: 0)
                await load()
            } catch {
                self.error = error.localizedDescription
            }
            isBusy = false
        }
    }
}
