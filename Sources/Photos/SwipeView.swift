import Photos
import SwiftUI

/// Merkt sich behaltene Aufnahmen, damit sie nicht erneut erscheinen.
enum KeptStore {
    private static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("kept.json")
    }

    static func load() -> Set<String> {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode(Set<String>.self, from: data)) ?? []
    }

    static func save(_ ids: Set<String>) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(ids).write(to: url, options: .atomic)
    }

    static func reset() { try? FileManager.default.removeItem(at: url) }
}

@MainActor
final class SwipeModel: ObservableObject {
    enum Phase { case loading, ready, denied }
    private enum Decision { case kept, trashed }

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var queue: [PHAsset] = []
    @Published private(set) var index = 0
    @Published private(set) var trash: [PHAsset] = []
    private var history: [Decision] = []
    private var kept = KeptStore.load()

    var current: PHAsset? { index < queue.count ? queue[index] : nil }
    /// Nächste und aktuelle Karte, die aktuelle liegt oben.
    var visible: [PHAsset] { Array(queue.dropFirst(index).prefix(2).reversed()) }
    var canUndo: Bool { !history.isEmpty }

    func load(_ source: MediaSource) async {
        phase = .loading
        guard await PhotoLibrary.requestAccess() else {
            phase = .denied
            return
        }
        let skipFavorites = AppSettings.shared.skipFavorites
        let marked = Set(trash.map(\.localIdentifier))
        let all = await PhotoLibrary.assets(source)
        guard !Task.isCancelled else { return }
        queue = all.filter {
            !kept.contains($0.localIdentifier) && !marked.contains($0.localIdentifier)
                && !(skipFavorites && $0.isFavorite)
        }
        index = 0
        history = []
        phase = .ready
    }

    func decide(delete: Bool) {
        guard let asset = current else { return }
        if delete {
            trash.append(asset)
            history.append(.trashed)
        } else {
            kept.insert(asset.localIdentifier)
            history.append(.kept)
        }
        index += 1
        Haptics.tap()
    }

    func undo() {
        guard let last = history.popLast(), index > 0 else { return }
        index -= 1
        switch last {
        case .kept: kept.remove(queue[index].localIdentifier)
        case .trashed: trash.removeLast()
        }
    }

    func persist() { KeptStore.save(kept) }

    /// Liefert `true`, wenn der Papierkorb wirklich geleert wurde.
    func emptyTrash() async throws -> Bool {
        let assets = trash
        guard let bytes = try await PhotoLibrary.delete(assets) else { return false }
        AppSettings.shared.record(items: assets.count, bytes: bytes)
        trash = []
        // Gelöschtes lässt sich nicht mehr per Rückgängig zurückholen.
        history = []
        return true
    }
}

struct SwipeView: View {
    @StateObject private var model = SwipeModel()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var source: MediaSource = .all
    @State private var offset: CGSize = .zero
    @State private var isFlying = false
    @State private var isDeleting = false
    @State private var askClose = false
    @State private var playing: PlayingVideo?
    @State private var error: String?

    var body: some View {
        VStack(spacing: 16) {
            header
            Picker("Auswahl", selection: $source) {
                ForEach(MediaSource.swipeFilters) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(isFlying || isDeleting)
            deck
            controls
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Theme.background.ignoresSafeArea())
        .task(id: source) { await model.load(source) }
        .onDisappear { model.persist() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.persist() }
        }
        .sheet(item: $playing) { VideoPlayerSheet(asset: $0.asset) }
        .errorAlert($error)
        .confirmationDialog(
            "\(model.trash.count) Aufnahmen sind noch vorgemerkt",
            isPresented: $askClose,
            titleVisibility: .visible
        ) {
            Button("Jetzt löschen", role: .destructive) { emptyTrash(thenClose: true) }
            Button("Verwerfen und schließen") { dismiss() }
            Button("Weiter wischen", role: .cancel) {}
        }
    }

    private var header: some View {
        HStack {
            Button {
                if model.trash.isEmpty { dismiss() } else { askClose = true }
            } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .background(Theme.card, in: Circle())
            }
            .accessibilityLabel("Schließen")
            Spacer()
            if model.phase == .ready {
                Text("\(max(0, model.queue.count - model.index)) übrig")
                    .font(.headline)
                    .monospacedDigit()
            }
            Spacer()
            Button { emptyTrash(thenClose: false) } label: {
                Group {
                    if isDeleting {
                        ProgressView()
                    } else {
                        Label("\(model.trash.count)", systemImage: "trash.fill").monospacedDigit()
                    }
                }
                .font(.headline)
                .foregroundStyle(Theme.danger)
                .padding(.horizontal, 14)
                .frame(minWidth: 44, minHeight: 44)
                .background(Theme.card, in: Capsule())
            }
            .disabled(model.trash.isEmpty || isDeleting)
            .accessibilityLabel("\(model.trash.count) vorgemerkte löschen")
        }
    }

    @ViewBuilder private var deck: some View {
        GeometryReader { geometry in
            ZStack {
                switch model.phase {
                case .loading:
                    ProgressView()
                case .denied:
                    PhotoAccessDenied()
                case .ready:
                    if let current = model.current {
                        // Stabile Identität: Die untere Karte rückt mit bereits geladenem Bild nach oben.
                        ForEach(model.visible, id: \.localIdentifier) { asset in
                            card(asset, isTop: asset.localIdentifier == current.localIdentifier, width: geometry.size.width)
                        }
                    } else {
                        finished
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

    private func card(_ asset: PHAsset, isTop: Bool, width: CGFloat) -> some View {
        SwipeCard(asset: asset)
            .overlay { stamp.opacity(isTop ? 1 : 0) }
            .scaleEffect(isTop ? 1 : 0.94)
            .opacity(isTop ? 1 : 0.6)
            .offset(x: isTop ? offset.width : 0, y: isTop ? offset.height * 0.3 : 0)
            .rotationEffect(.degrees(isTop ? Double(offset.width / 22) : 0), anchor: .bottom)
            .onTapGesture {
                if asset.mediaType == .video { playing = PlayingVideo(asset: asset) }
            }
            .gesture(drag(width: width))
            .allowsHitTesting(isTop)
    }

    private var finished: some View {
        ContentUnavailableView {
            Label("Alles gesichtet", systemImage: "checkmark.seal")
        } description: {
            Text(model.trash.isEmpty
                ? "Hier gibt es nichts mehr zu entscheiden."
                : "\(model.trash.count) Aufnahmen warten auf das Löschen.")
        } actions: {
            if !model.trash.isEmpty {
                Button("Jetzt löschen") { emptyTrash(thenClose: false) }
                    .buttonStyle(DangerButtonStyle())
                    .frame(maxWidth: 240)
            }
        }
    }

    private var stamp: some View {
        let isDelete = offset.width > 0
        return Text(isDelete ? "Löschen" : "Behalten")
            .font(.title.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .padding(.vertical, 10)
            .background(isDelete ? AnyShapeStyle(Color(uiColor: UIColor(hex: 0xC8323F))) : AnyShapeStyle(Color(uiColor: UIColor(hex: 0x0B7A70))), in: Capsule())
            .opacity(min(1, Double(abs(offset.width)) / 90))
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button { fly(delete: false) } label: { Label("Behalten", systemImage: "arrow.left") }
                .buttonStyle(SoftButtonStyle())
            Button {
                withAnimation(.spring(duration: 0.3)) { model.undo() }
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.headline)
                    .frame(width: 50, height: 50)
                    .background(Theme.card, in: Circle())
            }
            .disabled(!model.canUndo || isFlying || isDeleting)
            .accessibilityLabel("Rückgängig")
            Button { fly(delete: true) } label: { Label("Löschen", systemImage: "arrow.right") }
                .buttonStyle(DangerButtonStyle())
        }
        .disabled(model.phase != .ready || (model.current == nil && !model.canUndo))
    }

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture()
            .onChanged { value in
                if !isFlying { offset = value.translation }
            }
            .onEnded { value in
                guard !isFlying else { return }
                let reach = value.predictedEndTranslation.width
                if abs(reach) > width * 0.45 && abs(value.translation.width) > 40 && (reach > 0) == (value.translation.width > 0) {
                    fly(delete: reach > 0)
                } else {
                    withAnimation(.spring(duration: 0.35)) { offset = .zero }
                }
            }
    }

    private func fly(delete: Bool) {
        guard !isFlying, !isDeleting, model.current != nil else { return }
        isFlying = true
        withAnimation(.easeOut(duration: 0.22)) {
            offset = CGSize(width: delete ? 620 : -620, height: offset.height)
        }
        Task {
            try? await Task.sleep(for: .milliseconds(220))
            model.decide(delete: delete)
            offset = .zero
            isFlying = false
        }
    }

    private func emptyTrash(thenClose: Bool) {
        guard !isDeleting else { return }
        isDeleting = true
        Task {
            do {
                let done = try await model.emptyTrash()
                if done && thenClose { dismiss() }
            } catch {
                self.error = error.localizedDescription
            }
            isDeleting = false
        }
    }
}

struct SwipeCard: View {
    let asset: PHAsset
    @State private var size: Int64 = 0

    var body: some View {
        AssetImage(asset: asset, side: 1400, fill: false)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay {
                if asset.mediaType == .video {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 64))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.5))
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text(caption)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(16)
            }
            .contentShape(Rectangle())
            .task { size = await PhotoLibrary.sizes([asset])[asset.localIdentifier] ?? 0 }
    }

    private var caption: String {
        var parts: [String] = []
        if let date = asset.creationDate { parts.append(date.formatted(date: .abbreviated, time: .omitted)) }
        if asset.mediaType == .video { parts.append(asset.durationText) }
        if size > 0 { parts.append(size.fileSizeText) }
        return parts.joined(separator: " · ")
    }
}
