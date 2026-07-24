import Photos
import SwiftUI

@MainActor
final class PhotoLibraryStore: NSObject, ObservableObject, PHPhotoLibraryChangeObserver {
    @Published private(set) var authorizationStatus: PHAuthorizationStatus
    @Published private(set) var deck: [PhotoDeckItem] = []
    @Published private(set) var currentIndex = 0
    @Published private(set) var pendingDeletionIDs: Set<String> = []
    @Published private(set) var keptCount = 0
    @Published private(set) var isLoadingLibrary = false
    @Published private(set) var isDeletingPhotos = false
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
    private var libraryChangeReloadTask: Task<Void, Never>?
    private var libraryLoadGeneration = 0
    private var needsReloadAfterCurrentLoad = false

    override init() {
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
        super.init()
        PHPhotoLibrary.shared().register(self)
    }

    deinit {
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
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

    var pendingDeletionCount: Int {
        pendingDeletionIDs.reduce(into: 0) { count, identifier in
            if allItemsByID[identifier] != nil {
                count += 1
            }
        }
    }

    var canUndo: Bool {
        !history.isEmpty
    }

    func startIfNeeded() {
        let newStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let statusChanged = newStatus != authorizationStatus
        authorizationStatus = newStatus

        guard canReadLibrary else {
            invalidateVisibleLibrary()
            return
        }

        if statusChanged {
            requestLibraryReload()
        } else if authorizationStatus == .limited && hasLoadedLibrary {
            // The limited selection can change in Settings without changing
            // the authorization status itself.
            requestLibraryReload()
        } else if !hasLoadedLibrary && !isLoadingLibrary {
            loadLibrary()
        }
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
                requestLibraryReload()
            } else {
                invalidateVisibleLibrary()
            }
        }
    }

    func loadLibrary() {
        guard canReadLibrary, !isLoadingLibrary else { return }

        isLoadingLibrary = true
        errorMessage = nil
        libraryLoadGeneration += 1
        let loadGeneration = libraryLoadGeneration
        let loadAuthorizationStatus = authorizationStatus
        let wasAlreadyLoaded = hasLoadedLibrary

        Task {
            let allItems = await loader.loadPhotoItems()
            guard loadGeneration == libraryLoadGeneration, canReadLibrary else {
                if loadGeneration == libraryLoadGeneration {
                    isLoadingLibrary = false
                }
                return
            }

            let currentAuthorizationStatus = PHPhotoLibrary.authorizationStatus(
                for: .readWrite
            )
            authorizationStatus = currentAuthorizationStatus
            if currentAuthorizationStatus != loadAuthorizationStatus {
                isLoadingLibrary = false
                needsReloadAfterCurrentLoad = false
                if canReadLibrary {
                    requestLibraryReload()
                } else {
                    invalidateVisibleLibrary()
                }
                return
            }

            if needsReloadAfterCurrentLoad {
                needsReloadAfterCurrentLoad = false
                isLoadingLibrary = false
                loadLibrary()
                return
            }

            let availableIDs = Set(allItems.map(\.id))

            if loadAuthorizationStatus == .authorized,
               currentAuthorizationStatus == .authorized {
                keptIDs.formIntersection(availableIDs)
                pendingDeletionIDs.formIntersection(availableIDs)
            }
            let refreshedItemsByID = Dictionary(
                uniqueKeysWithValues: allItems.map { ($0.id, $0) }
            )

            if wasAlreadyLoaded {
                let previousDeckIDs = Set(deck.map(\.id))
                let reviewedItems = deck.prefix(currentIndex).compactMap {
                    refreshedItemsByID[$0.id]
                }
                var remainingItems = deck.dropFirst(currentIndex).compactMap {
                    refreshedItemsByID[$0.id]
                }
                remainingItems.removeAll {
                    keptIDs.contains($0.id) || pendingDeletionIDs.contains($0.id)
                }

                let newUndecidedItems = allItems.filter {
                    !previousDeckIDs.contains($0.id)
                        && !keptIDs.contains($0.id)
                        && !pendingDeletionIDs.contains($0.id)
                }

                switch deckOrder {
                case .random:
                    remainingItems.append(contentsOf: newUndecidedItems.shuffled())
                case .newestFirst:
                    remainingItems = ordered(
                        remainingItems + newUndecidedItems,
                        using: .newestFirst
                    )
                }

                deck = reviewedItems + remainingItems
                currentIndex = reviewedItems.count
                allItemsByID = refreshedItemsByID
                history = history.compactMap { record in
                    guard let item = refreshedItemsByID[record.item.id] else {
                        return nil
                    }
                    return PhotoDecisionRecord(
                        item: item,
                        decision: record.decision
                    )
                }
                keptCount = keptIDs.count
                hasLoadedLibrary = true
                isLoadingLibrary = false
                scheduleProgressSave()
                return
            }

            allItemsByID = refreshedItemsByID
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

    func decideCurrentPhoto(
        _ decision: PhotoDecision,
        expectedItemID: String
    ) {
        guard let item = currentItem, item.id == expectedItemID else { return }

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
        guard !isDeletingPhotos else { return }
        pendingDeletionIDs.remove(item.id)
        keptIDs.insert(item.id)
        if let historyIndex = history.lastIndex(where: { $0.item.id == item.id }) {
            history[historyIndex] = PhotoDecisionRecord(
                item: item,
                decision: .keep
            )
        }
        keptCount = keptIDs.count
        scheduleProgressSave()
    }

    func reviewKeptPhotosAgain() {
        if authorizationStatus == .limited {
            keptIDs.subtract(allItemsByID.keys)
        } else {
            keptIDs.removeAll()
        }
        keptCount = keptIDs.count
        hasLoadedLibrary = false
        scheduleProgressSave()
        loadLibrary()
    }

    func refreshForNewPhotos() {
        hasLoadedLibrary = false
        loadLibrary()
    }

    func deletePendingPhotos() {
        guard !isDeletingPhotos else { return }
        let identifiers = pendingDeletionItems.map(\.id)
        guard !identifiers.isEmpty else { return }

        let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        guard assets.count > 0 else {
            errorMessage = "待删除的照片已不可用。"
            return
        }

        isDeletingPhotos = true
        var availableIdentifiers = Set<String>()
        assets.enumerateObjects { asset, _, _ in
            availableIdentifiers.insert(asset.localIdentifier)
        }

        Task {
            defer {
                isDeletingPhotos = false
            }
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
        progressSaveTask = Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            progressFile.save(snapshot)
        }
    }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor [weak self] in
            self?.scheduleLibraryReload()
        }
    }

    private func scheduleLibraryReload() {
        libraryChangeReloadTask?.cancel()
        libraryChangeReloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, let self else { return }

            self.authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            if self.canReadLibrary {
                self.requestLibraryReload()
            } else {
                self.invalidateVisibleLibrary()
            }
        }
    }

    private func requestLibraryReload() {
        guard canReadLibrary else {
            invalidateVisibleLibrary()
            return
        }

        if isLoadingLibrary {
            needsReloadAfterCurrentLoad = true
            return
        }

        loadLibrary()
    }

    private func invalidateVisibleLibrary() {
        libraryLoadGeneration += 1
        libraryChangeReloadTask?.cancel()
        libraryChangeReloadTask = nil
        needsReloadAfterCurrentLoad = false
        hasLoadedLibrary = false
        isLoadingLibrary = false
        deck = []
        currentIndex = 0
        allItemsByID = [:]
        history.removeAll()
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
