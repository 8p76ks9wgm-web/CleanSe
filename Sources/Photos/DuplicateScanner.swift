import Photos
import SwiftUI

struct DuplicateGroup: Identifiable {
    let id: String
    /// Beste Version zuerst.
    var assets: [PHAsset]
    let isSame: Bool
    var sizes: [String: Int64]
}

@MainActor
final class DuplicateScanner: ObservableObject {
    enum Phase: Equatable { case idle, scanning, done, denied }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var progress = 0.0
    @Published private(set) var groups: [DuplicateGroup] = []
    @Published var selected: Set<String> = []

    private var task: Task<Void, Never>?

    var selectedAssets: [PHAsset] {
        groups.flatMap(\.assets).filter { selected.contains($0.localIdentifier) }
    }

    var selectedBytes: Int64 {
        groups.reduce(Int64(0)) { sum, group in
            sum + group.sizes.reduce(Int64(0)) { selected.contains($1.key) ? $0 + $1.value : $0 }
        }
    }

    func scan(strictness: Strictness, videos: Bool, preselect: Bool) {
        task?.cancel()
        phase = .scanning
        progress = 0
        groups = []
        selected = []
        task = Task {
            guard await PhotoLibrary.requestAccess() else {
                phase = .denied
                return
            }
            let assets = await PhotoLibrary.assets(videos ? .all : .photos)
            let found = await FingerprintEngine.findGroups(assets, strictness: strictness) { value in
                Task { @MainActor [weak self] in
                    guard let self, value > self.progress else { return }
                    self.progress = value
                }
            }
            if Task.isCancelled { return }
            groups = found
            if preselect { selectCopies() }
            phase = .done
        }
    }

    func cancel() {
        task?.cancel()
        phase = .idle
    }

    /// Wählt in sicheren Gruppen alles außer der besten Version und Favoriten aus.
    func selectCopies() {
        let copies = groups.filter(\.isSame).flatMap { $0.assets.dropFirst() }
        selected = Set(copies.filter { !$0.isFavorite }.map(\.localIdentifier))
    }

    func toggle(_ asset: PHAsset) {
        if selected.remove(asset.localIdentifier) == nil { selected.insert(asset.localIdentifier) }
    }

    func deleteSelected() async throws {
        let assets = selectedAssets
        guard let bytes = try await PhotoLibrary.delete(assets) else { return }
        AppSettings.shared.record(items: assets.count, bytes: bytes)
        let gone = Set(assets.map(\.localIdentifier))
        groups = groups.compactMap { group in
            var group = group
            group.assets.removeAll { gone.contains($0.localIdentifier) }
            return group.assets.count > 1 ? group : nil
        }
        selected = []
    }
}

enum FingerprintEngine {
    private static var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("fingerprints-v1.json")
    }

    private static func key(_ asset: PHAsset) -> String {
        "\(asset.localIdentifier)|\(asset.modificationDate?.timeIntervalSince1970 ?? 0)"
    }

    static func findGroups(
        _ assets: [PHAsset],
        strictness: Strictness,
        progress: @escaping @Sendable (Double) -> Void
    ) async -> [DuplicateGroup] {
        var cache: [String: Fingerprint] = [:]
        if let data = try? Data(contentsOf: cacheURL),
           let stored = try? JSONDecoder().decode([String: Fingerprint].self, from: data) {
            cache = stored
        }

        var fresh: [String: Fingerprint] = [:]
        var usable: [PHAsset] = []
        var prints: [Fingerprint] = []
        let batchSize = 48
        var start = 0
        while start < assets.count {
            if Task.isCancelled { return [] }
            let batch = Array(assets[start..<min(start + batchSize, assets.count)])
            let known = cache
            let results = await withTaskGroup(of: (Int, Fingerprint?).self) { group in
                for (index, asset) in batch.enumerated() {
                    let cached = known[key(asset)]
                    group.addTask { (index, cached ?? fingerprint(asset)) }
                }
                var collected = [Fingerprint?](repeating: nil, count: batch.count)
                for await (index, print) in group { collected[index] = print }
                return collected
            }
            for (asset, print) in zip(batch, results) {
                guard let print else { continue }
                fresh[key(asset)] = print
                usable.append(asset)
                prints.append(print)
            }
            start += batchSize
            progress(min(1, Double(start) / Double(assets.count)) * 0.95)
        }

        if let data = try? JSONEncoder().encode(fresh) { try? data.write(to: cacheURL, options: .atomic) }

        let found = DuplicateLogic.groups(prints, strictness: strictness) { Task.isCancelled }
        return found.map { group in
            let members = group.indices.map { usable[$0] }
            var sizes: [String: Int64] = [:]
            for asset in members { sizes[asset.localIdentifier] = PhotoLibrary.fileSize(asset) }
            let ranked = members.sorted { a, b in
                if a.isFavorite != b.isFavorite { return a.isFavorite }
                let pixelsA = a.pixelWidth * a.pixelHeight
                let pixelsB = b.pixelWidth * b.pixelHeight
                if pixelsA != pixelsB { return pixelsA > pixelsB }
                return (sizes[a.localIdentifier] ?? 0) > (sizes[b.localIdentifier] ?? 0)
            }
            return DuplicateGroup(id: ranked[0].localIdentifier, assets: ranked, isSame: group.isSame, sizes: sizes)
        }
    }

    private static func fingerprint(_ asset: PHAsset) -> Fingerprint? {
        autoreleasepool {
            guard let image = smallImage(asset), let pixels = sample(image) else { return nil }
            let hash = DuplicateLogic.hashes(rgba: pixels)
            var print = Fingerprint(
                horizontal: hash.h, vertical: hash.v,
                red: hash.r, green: hash.g, blue: hash.b,
                width: asset.pixelWidth, height: asset.pixelHeight,
                duration: asset.duration,
                created: asset.creationDate?.timeIntervalSince1970 ?? 0,
                fileSize: nil
            )
            if print.isFlat { print.fileSize = PhotoLibrary.fileSize(asset) }
            return print
        }
    }

    private static func smallImage(_ asset: PHAsset) -> CGImage? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .fastFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        var output: UIImage?
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: 120, height: 120),
            contentMode: .aspectFit,
            options: options
        ) { image, _ in output = image }
        return output?.cgImage
    }

    private static func sample(_ image: CGImage) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: 9 * 9 * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 9, height: 9,
                bitsPerComponent: 8, bytesPerRow: 36,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: 9, height: 9))
            return true
        }
        return drawn ? pixels : nil
    }
}
