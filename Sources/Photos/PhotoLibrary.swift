import AVKit
import Photos
import SwiftUI

/// Was in einer Medienansicht gezeigt wird.
enum MediaSource: Hashable, Identifiable {
    case all, photos, videos, screenshots
    case album(id: String, title: String)

    var id: String {
        switch self {
        case .all: return "all"
        case .photos: return "photos"
        case .videos: return "videos"
        case .screenshots: return "screenshots"
        case .album(let id, _): return id
        }
    }
    var title: String {
        switch self {
        case .all: return "Alle"
        case .photos: return "Fotos"
        case .videos: return "Videos"
        case .screenshots: return "Screenshots"
        case .album(_, let title): return title
        }
    }
    static let swipeFilters: [MediaSource] = [.all, .photos, .videos, .screenshots]
}

struct AlbumInfo: Identifiable, Hashable {
    let id: String
    let title: String
    let count: Int
}

/// Zugriff auf die Fotomediathek. Bewusst ohne Actor-Bindung, weil Photos seine
/// Rückrufe auf eigenen Threads ausführt.
enum PhotoLibrary {
    static func requestAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }

    static func assets(_ source: MediaSource) async -> [PHAsset] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result: PHFetchResult<PHAsset>
        switch source {
        case .all:
            result = PHAsset.fetchAssets(with: options)
        case .photos:
            result = PHAsset.fetchAssets(with: .image, options: options)
        case .videos:
            result = PHAsset.fetchAssets(with: .video, options: options)
        case .screenshots:
            options.predicate = NSPredicate(
                format: "(mediaSubtypes & %d) != 0",
                PHAssetMediaSubtype.photoScreenshot.rawValue
            )
            result = PHAsset.fetchAssets(with: .image, options: options)
        case .album(let id, _):
            let albums = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil)
            guard let album = albums.firstObject else { return [] }
            result = PHAsset.fetchAssets(in: album, options: options)
        }
        guard result.count > 0 else { return [] }
        return result.objects(at: IndexSet(integersIn: 0..<result.count))
    }

    /// Alben, die Apps wie WhatsApp oder Instagram in der Mediathek anlegen, und eigene Alben.
    static func albums() async -> [AlbumInfo] {
        let result = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        guard result.count > 0 else { return [] }
        return result.objects(at: IndexSet(integersIn: 0..<result.count)).compactMap { album in
            let count = PHAsset.fetchAssets(in: album, options: nil).count
            guard count > 0 else { return nil }
            return AlbumInfo(id: album.localIdentifier, title: album.localizedTitle ?? "Album", count: count)
        }
        .sorted { $0.count > $1.count }
    }

    /// Größe aller Bestandteile (z. B. Foto und Live-Video) in Bytes.
    static func fileSize(_ asset: PHAsset) -> Int64 {
        PHAssetResource.assetResources(for: asset).reduce(Int64(0)) { sum, resource in
            guard resource.responds(to: Selector(("fileSize"))),
                  let size = resource.value(forKey: "fileSize") as? NSNumber
            else { return sum }
            return sum + size.int64Value
        }
    }

    static func sizes(_ assets: [PHAsset]) async -> [String: Int64] {
        var sizes: [String: Int64] = [:]
        for asset in assets {
            if Task.isCancelled { break }
            sizes[asset.localIdentifier] = fileSize(asset)
        }
        return sizes
    }

    /// Löscht nach der Sicherheitsabfrage von iOS. Liefert `nil`, wenn abgebrochen wurde,
    /// sonst die Größe der gelöschten Elemente.
    static func delete(_ assets: [PHAsset]) async throws -> Int64? {
        guard !assets.isEmpty else { return 0 }
        let bytes = await sizes(assets).values.reduce(0, +)
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets as NSArray)
            }
            return bytes
        } catch let error as PHPhotosError where error.code == .userCancelled {
            return nil
        }
    }

    static func images(for asset: PHAsset, side: CGFloat, fill: Bool) -> AsyncStream<UIImage> {
        AsyncStream { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true
            let id = PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: side, height: side),
                contentMode: fill ? .aspectFill : .aspectFit,
                options: options
            ) { image, info in
                if let image { continuation.yield(image) }
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if !degraded { continuation.finish() }
            }
            continuation.onTermination = { reason in
                if case .cancelled = reason { PHImageManager.default().cancelImageRequest(id) }
            }
        }
    }

    static func playerItem(for asset: PHAsset) async -> AVPlayerItem? {
        await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .automatic
            PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
                continuation.resume(returning: item)
            }
        }
    }
}

/// Bild eines Mediums, das sich dem verfügbaren Platz anpasst.
struct AssetImage: View {
    let asset: PHAsset
    var side: CGFloat = 360
    var fill = true
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Theme.track
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                ProgressView()
            }
        }
        .task(id: asset.localIdentifier) {
            image = nil
            for await next in PhotoLibrary.images(for: asset, side: side, fill: fill) {
                image = next
            }
        }
    }
}

/// Quadratische Kachel mit Auswahlhaken.
struct AssetTile: View {
    let asset: PHAsset
    let isSelected: Bool
    var badge: String? = nil
    var size: Int64? = nil

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { AssetImage(asset: asset) }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Theme.danger, lineWidth: isSelected ? 3 : 0)
            }
            .overlay(alignment: .topTrailing) {
                SelectionMark(isOn: isSelected)
                    .shadow(radius: 3)
                    .padding(6)
            }
            .overlay(alignment: .topLeading) {
                if let badge { label(badge) }
            }
            .overlay(alignment: .bottomLeading) {
                if let text = detail { label(text) }
            }
            .contentShape(Rectangle())
    }

    private var detail: String? {
        var parts: [String] = []
        if asset.mediaType == .video { parts.append(asset.durationText) }
        if let size, size > 0 { parts.append(size.fileSizeText) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.black.opacity(0.6), in: Capsule())
            .padding(6)
    }
}

extension PHAsset {
    var durationText: String {
        let seconds = Int(duration.rounded())
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

struct VideoPlayerSheet: View {
    let asset: PHAsset
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                if let player {
                    VideoPlayer(player: player).ignoresSafeArea(edges: .bottom)
                } else if failed {
                    ContentUnavailableView("Video nicht verfügbar", systemImage: "video.slash")
                } else {
                    ProgressView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
        .task {
            if let item = await PhotoLibrary.playerItem(for: asset) {
                let new = AVPlayer(playerItem: item)
                player = new
                new.play()
            } else {
                failed = true
            }
        }
        .onDisappear { player?.pause() }
    }
}

struct PhotoAccessDenied: View {
    var body: some View {
        ContentUnavailableView {
            Label("Kein Zugriff auf Fotos", systemImage: "photo.badge.exclamationmark")
        } description: {
            Text("Erlaube CleanSe in den iOS-Einstellungen den Zugriff auf alle Fotos.")
        } actions: {
            Button("Einstellungen öffnen") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
        }
    }
}
