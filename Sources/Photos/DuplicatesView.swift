import Photos
import SwiftUI

struct PhotosHomeView: View {
    @State private var showSwipe = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    swipeCard
                    VStack(spacing: 18) {
                        NavigationLink { DuplicatesView() } label: {
                            FeatureRow(icon: "square.on.square", title: "Duplikate", subtitle: "Gleiche und ähnliche Aufnahmen")
                        }
                        NavigationLink { MediaGridView(source: .videos) } label: {
                            FeatureRow(icon: "video", title: "Große Videos", subtitle: "Nach Größe sortiert")
                        }
                        NavigationLink { MediaGridView(source: .screenshots) } label: {
                            FeatureRow(icon: "iphone", title: "Screenshots", subtitle: "Oft längst erledigt")
                        }
                        NavigationLink { AlbumListView() } label: {
                            FeatureRow(icon: "rectangle.stack", title: "Alben", subtitle: "Auch die von WhatsApp und Co.")
                        }
                    }
                    .buttonStyle(.plain)
                    .card()
                    Text("Gelöschtes liegt noch bis zu 30 Tage im Album Zuletzt gelöscht. Erst wenn du es dort leerst, wird der Speicher sofort frei.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .screenBackground()
            .navigationTitle("Fotos")
            .fullScreenCover(isPresented: $showSwipe) { SwipeView() }
        }
    }

    private var swipeCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                IconBadge(systemName: "hand.draw", size: 54)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Wischen").font(.title2.bold())
                    Text("Rechts löschen, links behalten").foregroundStyle(.secondary)
                }
            }
            Button("Jetzt wischen") { showSwipe = true }
                .buttonStyle(PrimaryButtonStyle())
        }
        .card()
    }
}

struct AlbumListView: View {
    @State private var albums: [AlbumInfo]?
    @State private var denied = false

    var body: some View {
        Group {
            if denied {
                PhotoAccessDenied()
            } else if let albums {
                if albums.isEmpty {
                    ContentUnavailableView("Keine Alben gefunden", systemImage: "rectangle.stack")
                } else {
                    List(albums) { album in
                        NavigationLink {
                            MediaGridView(source: .album(id: album.id, title: album.title))
                        } label: {
                            LabeledContent(album.title, value: "\(album.count)")
                        }
                    }
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenBackground()
        .navigationTitle("Alben")
        .task {
            guard await PhotoLibrary.requestAccess() else {
                denied = true
                return
            }
            albums = await PhotoLibrary.albums()
        }
    }
}

struct DuplicatesView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var scanner: DuplicateScanner
    @State private var isDeleting = false
    @State private var error: String?
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 8)]

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Duplikate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if scanner.phase == .done {
                    Menu {
                        Button("Kopien auswählen", systemImage: "checkmark.circle") { scanner.selectCopies() }
                        Button("Auswahl aufheben", systemImage: "circle") { scanner.selected = [] }
                        Button("Neu suchen", systemImage: "arrow.clockwise", action: start)
                    } label: {
                        Image(systemName: "ellipsis.circle").accessibilityLabel("Optionen")
                    }
                }
            }
            .errorAlert($error)
    }

    @ViewBuilder private var content: some View {
        switch scanner.phase {
        case .idle:
            ContentUnavailableView {
                Label("Duplikate finden", systemImage: "square.on.square")
            } description: {
                Text("CleanSe vergleicht deine Aufnahmen direkt auf dem iPhone. Beim ersten Mal kann das einige Minuten dauern.")
            } actions: {
                Button("Suche starten", action: start)
                    .buttonStyle(PrimaryButtonStyle())
                    .frame(maxWidth: 260)
            }
        case .scanning:
            VStack(spacing: 18) {
                Text("\(Int(scanner.progress * 100)) %")
                    .font(.system(size: 56, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                ProgressView(value: scanner.progress).frame(width: 220)
                Text("Aufnahmen werden verglichen. Lass die App dabei geöffnet.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Abbrechen") { scanner.cancel() }
            }
            .padding(40)
        case .denied:
            PhotoAccessDenied()
        case .done:
            if scanner.groups.isEmpty {
                ContentUnavailableView(
                    "Keine Duplikate",
                    systemImage: "checkmark.seal",
                    description: Text("In den Einstellungen kannst du die Erkennung großzügiger stellen.")
                )
            } else {
                results
            }
        }
    }

    private var results: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                ForEach(scanner.groups) { group in groupCard(group) }
            }
            .padding(16)
        }
        .safeAreaInset(edge: .bottom) {
            DeleteBar(
                title: "\(scanner.selected.count) löschen (\(scanner.selectedBytes.fileSizeText))",
                isBusy: isDeleting,
                isEnabled: !scanner.selected.isEmpty,
                action: delete
            )
        }
    }

    private func groupCard(_ group: DuplicateGroup) -> some View {
        let allSelected = group.assets.allSatisfy { scanner.selected.contains($0.localIdentifier) }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(group.isSame ? "Nahezu identisch" : "Ähnlich").font(.headline)
                Spacer()
                if let date = group.assets[0].creationDate {
                    Text(date, format: .dateTime.day().month().year())
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(group.assets, id: \.localIdentifier) { asset in
                    AssetTile(
                        asset: asset,
                        isSelected: scanner.selected.contains(asset.localIdentifier),
                        badge: asset.localIdentifier == group.id ? "Beste" : nil,
                        size: group.sizes[asset.localIdentifier]
                    )
                    .onTapGesture {
                        Haptics.tap()
                        scanner.toggle(asset)
                    }
                    .contextMenu {
                        Button("Auswahl umkehren") { scanner.toggle(asset) }
                    } preview: {
                        AssetImage(asset: asset, side: 1200, fill: false).frame(width: 340, height: 440)
                    }
                }
            }
            if allSelected {
                Label("Alle ausgewählt, es bleibt keine Version übrig.", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
            }
        }
        .card(padding: 14)
    }

    private func start() {
        scanner.scan(strictness: settings.strictness, videos: settings.scanVideos, preselect: settings.preselect)
    }

    private func delete() {
        isDeleting = true
        Task {
            do { try await scanner.deleteSelected() } catch { self.error = error.localizedDescription }
            isDeleting = false
        }
    }
}

struct MediaGridView: View {
    let source: MediaSource
    @State private var assets: [PHAsset]?
    @State private var sizes: [String: Int64] = [:]
    @State private var selected: Set<String> = []
    @State private var denied = false
    @State private var isDeleting = false
    @State private var error: String?
    @State private var playing: PlayingVideo?
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 6)]

    var body: some View {
        Group {
            if denied {
                PhotoAccessDenied()
            } else if let assets {
                if assets.isEmpty {
                    ContentUnavailableView("Nichts gefunden", systemImage: "checkmark.seal")
                } else {
                    grid(assets)
                }
            } else {
                ProgressView("Wird geladen")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(source.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let assets, !assets.isEmpty {
                Button(selected.count == assets.count ? "Keine" : "Alle auswählen") {
                    selected = selected.count == assets.count ? [] : Set(assets.map(\.localIdentifier))
                }
            }
        }
        .sheet(item: $playing) { VideoPlayerSheet(asset: $0.asset) }
        .errorAlert($error)
        .task { await load() }
    }

    private func grid(_ assets: [PHAsset]) -> some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(assets, id: \.localIdentifier) { asset in
                    AssetTile(
                        asset: asset,
                        isSelected: selected.contains(asset.localIdentifier),
                        size: sizes[asset.localIdentifier]
                    )
                    .onTapGesture {
                        Haptics.tap()
                        if selected.remove(asset.localIdentifier) == nil { selected.insert(asset.localIdentifier) }
                    }
                    .contextMenu {
                        Button("Auswahl umkehren", systemImage: "checkmark.circle") {
                            if selected.remove(asset.localIdentifier) == nil { selected.insert(asset.localIdentifier) }
                        }
                        if asset.mediaType == .video {
                            Button("Abspielen", systemImage: "play") { playing = PlayingVideo(asset: asset) }
                        }
                    } preview: {
                        AssetImage(asset: asset, side: 1200, fill: false).frame(width: 340, height: 440)
                    }
                }
            }
            .padding(12)
        }
        .safeAreaInset(edge: .bottom) {
            DeleteBar(
                title: selected.isEmpty ? "Zum Auswählen antippen" : "\(selected.count) löschen (\(selectedBytes.fileSizeText))",
                isBusy: isDeleting,
                isEnabled: !selected.isEmpty,
                action: delete
            )
        }
    }

    private var selectedBytes: Int64 {
        selected.reduce(Int64(0)) { $0 + (sizes[$1] ?? 0) }
    }

    private func load() async {
        guard assets == nil else { return }
        guard await PhotoLibrary.requestAccess() else {
            denied = true
            return
        }
        let loaded = await PhotoLibrary.assets(source)
        if source == .videos {
            // Erst messen, dann anzeigen, sonst springt die Sortierung.
            let measured = await PhotoLibrary.sizes(loaded)
            sizes = measured
            assets = loaded.sorted { (measured[$0.localIdentifier] ?? 0) > (measured[$1.localIdentifier] ?? 0) }
        } else {
            assets = loaded
            sizes = await PhotoLibrary.sizes(loaded)
        }
    }

    private func delete() {
        let targets = (assets ?? []).filter { selected.contains($0.localIdentifier) }
        isDeleting = true
        Task {
            do {
                if let bytes = try await PhotoLibrary.delete(targets) {
                    AppSettings.shared.record(items: targets.count, bytes: bytes)
                    assets?.removeAll { selected.contains($0.localIdentifier) }
                    selected = []
                }
            } catch {
                self.error = error.localizedDescription
            }
            isDeleting = false
        }
    }
}

struct PlayingVideo: Identifiable {
    let asset: PHAsset
    var id: String { asset.localIdentifier }
}
