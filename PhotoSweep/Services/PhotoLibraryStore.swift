import Photos
import SwiftUI

@MainActor
final class PhotoLibraryStore: ObservableObject {
    @Published private(set) var authorizationStatus: PHAuthorizationStatus
    @Published private(set) var deck: [PhotoDeckItem] = []
    @Published private(set) var currentIndex = 0
    @Published private(set) var pendingDeletionIDs: Set<String> = []
    @Published private(set) var keptCount = 0
    @Published private(set) var isLoadingLibrary = false
    @Published private(set) var deckOrder: PhotoDeckOrder
    @Published var errorMessage: String?
    @Published var completionMessage: String?

    private static let deckOrderDefaultsKey = "PhotoSweep.deckOrder"
    private let loader = PhotoLibraryLoader()
    private let progressFile: PhotoProgressFile
    private var keptIDs: Set<String>
    private var allItemsByID: [String: PhotoDeckItem] = [:]
    private var history: [PhotoDecisionRecord] = []
    private var hasLoadedLibrary = false
    private var progressSaveTask: Task<Void, Never>?

    init() {
        let progressFile = PhotoProgressFile()
        self.progressFile = progressFile
        authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        deckOrder = PhotoDeckOrder(
            rawValue: UserDefaults.standard.string(forKey: Self.deckOrderDefaultsKey) ?? ""
        ) ?? .random
        let savedProgress = progressFile.load()
        keptIDs = Set(savedProgress.keptIDs)
        pendingDeletionIDs = Set(savedProgress.pendingDeletionIDs)
        keptCount = keptIDs.count
    }

    var canReadLibrary: Bool {
        authorizationStatus == .authorized || authorizationStatus == .limited
    }

    var isLimited: Bool {
        authorizationStatus == .limited
    }

    var currentItem: PhotoDeckItem? {
        guard deck.indices.contains(currentIndex) else { return nil }
        return deck[currentIndex]
    }

    var remainingCount: Int {
        max(0, deck.count - currentIndex)
    }

    var pendingDeletionItems: [PhotoDeckItem] {
        pendingDeletionIDs
            .compactMap { allItemsByID[$0] }
            .sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
    }

    var canUndo: Bool {
        !history.isEmpty
    }

    func startIfNeeded() {
        authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard canReadLibrary, !hasLoadedLibrary else { return }
        loadLibrary()
    }

    func requestAccess() {
        Task {
            let status = await withCheckedContinuation { continuation in
                PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                    continuation.resume(returning: status)
                }
            }
            authorizationStatus = status
            if canReadLibrary {
                loadLibrary()
            }
        }
    }

    func loadLibrary() {
        guard canReadLibrary, !isLoadingLibrary else { return }

        isLoadingLibrary = true
        errorMessage = nil

        Task {
            let allItems = await loader.loadPhotoItems()
            let availableIDs = Set(allItems.map(\.id))

            keptIDs.formIntersection(availableIDs)
            pendingDeletionIDs.formIntersection(availableIDs)
            allItemsByID = Dictionary(uniqueKeysWithValues: allItems.map { ($0.id, $0) })

            let undecidedItems = allItems.filter {
                !keptIDs.contains($0.id) && !pendingDeletionIDs.contains($0.id)
            }
            deck = ordered(undecidedItems, using: deckOrder)
            currentIndex = 0
            history.removeAll()
            keptCount = keptIDs.count
            hasLoadedLibrary = true
            isLoadingLibrary = false
            scheduleProgressSave()
        }
    }

    func setDeckOrder(_ order: PhotoDeckOrder) {
        guard deckOrder != order else { return }

        deckOrder = order
        let reviewedItems = deck.prefix(currentIndex)
        let remainingItems = deck.dropFirst(currentIndex)
        deck = Array(reviewedItems) + ordered(Array(remainingItems), using: order)
        UserDefaults.standard.set(order.rawValue, forKey: Self.deckOrderDefaultsKey)
    }

    func decideCurrentPhoto(_ decision: PhotoDecision) {
        guard let item = currentItem else { return }

        switch decision {
        case .keep:
            keptIDs.insert(item.id)
            pendingDeletionIDs.remove(item.id)
        case .delete:
            pendingDeletionIDs.insert(item.id)
            keptIDs.remove(item.id)
        }

        history.append(PhotoDecisionRecord(item: item, decision: decision))
        currentIndex += 1
        keptCount = keptIDs.count
        scheduleProgressSave()
    }

    func undoLastDecision() {
        guard let record = history.popLast(), currentIndex > 0 else { return }

        currentIndex -= 1
        switch record.decision {
        case .keep:
            keptIDs.remove(record.item.id)
        case .delete:
            pendingDeletionIDs.remove(record.item.id)
        }

        keptCount = keptIDs.count
        scheduleProgressSave()
    }

    func keepPendingItem(_ item: PhotoDeckItem) {
        pendingDeletionIDs.remove(item.id)
        keptIDs.insert(item.id)
        keptCount = keptIDs.count
        scheduleProgressSave()
    }

    func reviewKeptPhotosAgain() {
        keptIDs.removeAll()
        keptCount = 0
        hasLoadedLibrary = false
        scheduleProgressSave()
        loadLibrary()
    }

    func refreshForNewPhotos() {
        hasLoadedLibrary = false
        loadLibrary()
    }

    func deletePendingPhotos() {
        let identifiers = Array(pendingDeletionIDs)
        guard !identifiers.isEmpty else { return }

        let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        guard assets.count > 0 else {
            errorMessage = "待删除的照片已不可用。"
            return
        }

        var availableIdentifiers = Set<String>()
        assets.enumerateObjects { asset, _, _ in
            availableIdentifiers.insert(asset.localIdentifier)
        }

        Task {
            do {
                try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<Void, Error>) in
                    PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest.deleteAssets(assets)
                    } completionHandler: { success, error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else if success {
                            continuation.resume(returning: ())
                        } else {
                            continuation.resume(throwing: PhotoDeletionError.unknown)
                        }
                    }
                }

                pendingDeletionIDs.subtract(availableIdentifiers)
                for identifier in availableIdentifiers {
                    allItemsByID.removeValue(forKey: identifier)
                }
                history.removeAll()
                saveProgressImmediately()
                completionMessage = "已将 \(availableIdentifiers.count) 个项目移到“最近删除”。"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func saveProgressImmediately() {
        progressSaveTask?.cancel()
        progressSaveTask = nil
        progressFile.save(progressSnapshot)
    }

    private func ordered(
        _ items: [PhotoDeckItem],
        using order: PhotoDeckOrder
    ) -> [PhotoDeckItem] {
        switch order {
        case .random:
            items.shuffled()
        case .newestFirst:
            items.sorted {
                let leftDate = $0.creationDate ?? .distantPast
                let rightDate = $1.creationDate ?? .distantPast
                if leftDate == rightDate {
                    return $0.id < $1.id
                }
                return leftDate > rightDate
            }
        }
    }

    private var progressSnapshot: PersistedPhotoProgress {
        PersistedPhotoProgress(
            keptIDs: Array(keptIDs),
            pendingDeletionIDs: Array(pendingDeletionIDs)
        )
    }

    private func scheduleProgressSave() {
        let snapshot = progressSnapshot
        let progressFile = progressFile

        progressSaveTask?.cancel()
        progressSaveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            progressFile.save(snapshot)
        }
    }
}

private actor PhotoLibraryLoader {
    func loadPhotoItems() -> [PhotoDeckItem] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(with: .image, options: options)

        var items: [PhotoDeckItem] = []
        items.reserveCapacity(result.count)

        result.enumerateObjects { asset, _, _ in
            let filename = PHAssetResource.assetResources(for: asset)
                .first(where: { $0.type == .photo || $0.type == .fullSizePhoto })?
                .originalFilename

            items.append(
                PhotoDeckItem(
                    id: asset.localIdentifier,
                    creationDate: asset.creationDate,
                    pixelWidth: asset.pixelWidth,
                    pixelHeight: asset.pixelHeight,
                    isLivePhoto: asset.mediaSubtypes.contains(.photoLive),
                    isFavorite: asset.isFavorite,
                    originalFilename: filename
                )
            )
        }

        return items
    }
}

private enum PhotoDeletionError: LocalizedError {
    case unknown

    var errorDescription: String? {
        "系统照片图库未能完成删除。"
    }
}

private struct PersistedPhotoProgress: Codable, Sendable {
    var keptIDs: [String] = []
    var pendingDeletionIDs: [String] = []
}

private struct PhotoProgressFile: Sendable {
    private let fileURL: URL

    init() {
        let fileManager = FileManager.default
        let baseURL = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? fileManager.temporaryDirectory
        let directoryURL = baseURL.appendingPathComponent(
            "PhotoSweep",
            isDirectory: true
        )
        try? fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        fileURL = directoryURL.appendingPathComponent("review-progress.json")
    }

    func load() -> PersistedPhotoProgress {
        guard let data = try? Data(contentsOf: fileURL),
              let progress = try? JSONDecoder().decode(
                PersistedPhotoProgress.self,
                from: data
              ) else {
            return PersistedPhotoProgress()
        }
        return progress
    }

    func save(_ progress: PersistedPhotoProgress) {
        guard let data = try? JSONEncoder().encode(progress) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
