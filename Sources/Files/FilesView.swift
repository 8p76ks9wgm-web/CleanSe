import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

enum FileKind: String, CaseIterable, Identifiable {
    case duplicate, leftover, archive, large
    var id: String { rawValue }
    var title: String {
        switch self {
        case .duplicate: return "Doppelte Dateien"
        case .leftover: return "Temporäre Reste"
        case .archive: return "Archive und Installationsdateien"
        case .large: return "Große Dateien (über 50 MB)"
        }
    }
}

struct FoundFile: Identifiable, Hashable {
    let url: URL
    let size: Int64
    let kind: FileKind
    let note: String
    var id: URL { url }
}

enum FileScanner {
    private static let leftovers: Set<String> = ["tmp", "temp", "log", "part", "partial", "crdownload", "download", "bak", "old", "cache"]
    private static let archives: Set<String> = ["zip", "rar", "7z", "tar", "gz", "dmg", "pkg", "ipa", "apk", "exe", "msi", "iso"]

    static func scan(_ folder: URL) async throws -> [FoundFile] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey]
        guard let walker = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { throw CocoaError(.fileReadNoPermission) }

        var files: [(url: URL, size: Int64, date: Date)] = []
        while let url = walker.nextObject() as? URL {
            try Task.checkCancellation()
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            // Nur in iCloud liegende Dateien belegen hier keinen Platz und würden erst geladen.
            if let status = values.ubiquitousItemDownloadingStatus, status == .notDownloaded { continue }
            files.append((url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast))
        }

        var result: [FoundFile] = []
        var known: Set<URL> = []
        let bySize = Dictionary(grouping: files.filter { $0.size > 0 }, by: { $0.size })
        for sameSize in bySize.values where sameSize.count > 1 {
            try Task.checkCancellation()
            var byHash: [SHA256.Digest: [(url: URL, size: Int64, date: Date)]] = [:]
            for file in sameSize {
                if let digest = try? hash(file.url) { byHash[digest, default: []].append(file) }
            }
            for copies in byHash.values where copies.count > 1 {
                // Die älteste Datei gilt als Original und wird nicht zum Löschen angeboten.
                let sorted = copies.sorted { $0.date < $1.date }
                known.insert(sorted[0].url)
                for copy in sorted.dropFirst() {
                    known.insert(copy.url)
                    result.append(FoundFile(url: copy.url, size: copy.size, kind: .duplicate, note: "Kopie von \(sorted[0].url.lastPathComponent)"))
                }
            }
        }
        for file in files where !known.contains(file.url) {
            let type = file.url.pathExtension.lowercased()
            let kind: FileKind
            if leftovers.contains(type) {
                kind = .leftover
            } else if archives.contains(type) {
                kind = .archive
            } else if file.size > 50_000_000 {
                kind = .large
            } else {
                continue
            }
            let place = file.url.deletingLastPathComponent().lastPathComponent
            result.append(FoundFile(url: file.url, size: file.size, kind: kind, note: "in \(place)"))
        }
        return result.sorted { $0.size > $1.size }
    }

    private static func hash(_ url: URL) throws -> SHA256.Digest {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize()
    }

    static func delete(_ files: [FoundFile]) async -> (deleted: Set<URL>, failed: Int) {
        var deleted: Set<URL> = []
        for file in files where (try? FileManager.default.removeItem(at: file.url)) != nil { deleted.insert(file.url) }
        return (deleted, files.count - deleted.count)
    }
}

struct FilesView: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var showPicker = false
    @State private var folder: URL?
    @State private var files: [FoundFile]?
    @State private var selected: Set<URL> = []
    @State private var isScanning = false
    @State private var isDeleting = false
    @State private var askDelete = false
    @State private var error: String?

    var body: some View {
        Group {
            if isScanning {
                ProgressView("Ordner wird durchsucht")
            } else if let files {
                if files.isEmpty {
                    ContentUnavailableView {
                        Label("Nichts Überflüssiges gefunden", systemImage: "checkmark.seal")
                    } actions: {
                        Button("Anderen Ordner wählen") { showPicker = true }
                    }
                } else {
                    list(files)
                }
            } else {
                intro
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenBackground()
        .navigationTitle("Dateien")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if files != nil {
                Button { showPicker = true } label: {
                    Image(systemName: "folder").accessibilityLabel("Ordner wählen")
                }
            }
        }
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): scan(url)
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .errorAlert($error)
        .onDisappear { folder?.stopAccessingSecurityScopedResource() }
    }

    private var intro: some View {
        ContentUnavailableView {
            Label("Ordner prüfen", systemImage: "folder.badge.gearshape")
        } description: {
            Text("Wähle einen Ordner aus der Dateien-App, zum Beispiel Downloads. CleanSe findet darin doppelte Dateien, Archive, Reste und große Dateien.")
        } actions: {
            Button("Ordner wählen") { showPicker = true }
                .buttonStyle(PrimaryButtonStyle())
                .frame(maxWidth: 260)
        }
    }

    private func list(_ files: [FoundFile]) -> some View {
        List {
            ForEach(FileKind.allCases) { kind in
                let entries = files.filter { $0.kind == kind }
                if !entries.isEmpty {
                    Section {
                        ForEach(entries) { file in row(file) }
                    } header: {
                        HStack {
                            Text(kind.title)
                            Spacer()
                            Button("Alle") { selected.formUnion(entries.map(\.url)) }.font(.footnote.weight(.semibold))
                        }
                    }
                    .listRowBackground(Theme.card)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            DeleteBar(
                title: "\(selected.count) löschen (\(selectedBytes.fileSizeText))",
                isBusy: isDeleting,
                isEnabled: !selected.isEmpty
            ) { askDelete = true }
        }
        .confirmationDialog("\(selected.count) Dateien endgültig löschen?", isPresented: $askDelete, titleVisibility: .visible) {
            Button("Endgültig löschen", role: .destructive, action: delete)
        } message: {
            Text("Das lässt sich nicht rückgängig machen. Dateien aus iCloud Drive verschwinden auch auf deinen anderen Geräten.")
        }
    }

    private func row(_ file: FoundFile) -> some View {
        Button {
            Haptics.tap()
            if selected.remove(file.url) == nil { selected.insert(file.url) }
        } label: {
            HStack(spacing: 12) {
                SelectionMark(isOn: selected.contains(file.url))
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.url.lastPathComponent).lineLimit(2)
                    Text(file.note).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(file.size.fileSizeText).font(.subheadline).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var selectedBytes: Int64 {
        (files ?? []).reduce(Int64(0)) { selected.contains($1.url) ? $0 + $1.size : $0 }
    }

    private func scan(_ url: URL) {
        folder?.stopAccessingSecurityScopedResource()
        folder = url.startAccessingSecurityScopedResource() ? url : nil
        selected = []
        isScanning = true
        Task {
            do { files = try await FileScanner.scan(url) } catch { self.error = error.localizedDescription }
            isScanning = false
        }
    }

    private func delete() {
        let targets = (files ?? []).filter { selected.contains($0.url) }
        isDeleting = true
        Task {
            let result = await FileScanner.delete(targets)
            let bytes = targets.reduce(Int64(0)) { result.deleted.contains($1.url) ? $0 + $1.size : $0 }
            files?.removeAll { result.deleted.contains($0.url) }
            selected.subtract(result.deleted)
            settings.record(items: result.deleted.count, bytes: bytes)
            if result.failed > 0 { error = "\(result.failed) Dateien konnten nicht gelöscht werden." }
            isDeleting = false
        }
    }
}
