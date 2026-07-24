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
    @Published private(set) var libraryRevision = 0
    @Published private(set) var isProgressPersistenceAvailable: Bool
    @Published private(set) var canResetProgress: Bool
    @Published var errorMessage: String?
    @Published var completionMessage: String?

    private static let deckOrderDefaultsKey = "PhotoSweep.deckOrder"
    private static let pendingKeptReviewResetDefaultsKey =
        "PhotoSweep.pendingKeptReviewReset"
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
    private var needsReloadAfterDeletion = false
    private var pendingKeptReviewReset = false
    private var shouldClearPersistedKeptReviewIntentAfterSave = false

    override init() {
        let progressFile = PhotoProgressFile()
        self.progressFile = progressFile
        authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        deckOrder = PhotoDeckOrder(
            rawValue: UserDefaults.standard.string(forKey: Self.deckOrderDefaultsKey) ?? ""
        ) ?? .random
        let progressLoadResult = progressFile.load()
        let savedProgress = progressLoadResult.progress
        isProgressPersistenceAvailable = progressLoadResult.allowsWrites
        canResetProgress = progressLoadResult.canReset
        keptIDs = Set(savedProgress.keptIDs)
        pendingDeletionIDs = Set(savedProgress.pendingDeletionIDs)
        pendingKeptReviewReset = UserDefaults.standard.bool(
            forKey: Self.pendingKeptReviewResetDefaultsKey
        )
        keptCount = keptIDs.count
        super.init()
        errorMessage = progressLoadResult.userMessage
        completionMessage = progressLoadResult.recoveryMessage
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
        isProgressPersistenceAvailable
            && !isLoadingLibrary
            && !isDeletingPhotos
            && currentIndex > 0
            && !history.isEmpty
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
        guard canReadLibrary else { return }
        guard !isDeletingPhotos else {
            needsReloadAfterDeletion = true
            return
        }
        guard !isLoadingLibrary else { return }

        isLoadingLibrary = true
        if isProgressPersistenceAvailable {
            errorMessage = nil
        }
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

            if pendingKeptReviewReset {
                if currentAuthorizationStatus == .limited {
                    keptIDs.subtract(availableIDs)
                } else {
                    keptIDs.removeAll()
                }
                pendingKeptReviewReset = false
                shouldClearPersistedKeptReviewIntentAfterSave = true
                saveProgressImmediately()
            }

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
                PhotoMediaPipeline.shared.invalidateForLibraryChange()
                libraryRevision &+= 1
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
            PhotoMediaPipeline.shared.invalidateForLibraryChange()
            libraryRevision &+= 1
            isLoadingLibrary = false
            scheduleProgressSave()
        }
    }

    func setDeckOrder(_ order: PhotoDeckOrder) {
        guard deckOrder != order, !isLoadingLibrary, !isDeletingPhotos else {
            return
        }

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
        guard isProgressPersistenceAvailable,
              !isDeletingPhotos,
              let item = currentItem,
              item.id == expectedItemID else {
            return
        }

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
        guard isProgressPersistenceAvailable,
              !isLoadingLibrary,
              !isDeletingPhotos,
              currentIndex > 0,
              let record = history.popLast() else {
            return
        }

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
        keepPendingItems(withIDs: [item.id])
    }

    func keepPendingItems(withIDs requestedIDs: Set<String>) {
        guard isProgressPersistenceAvailable,
              !isLoadingLibrary,
              !isDeletingPhotos else {
            return
        }

        let visibleItemIDs = Set(allItemsByID.keys)
        let validIDs = requestedIDs
            .intersection(pendingDeletionIDs)
            .intersection(visibleItemIDs)
        guard !validIDs.isEmpty else { return }

        pendingDeletionIDs.subtract(validIDs)
        keptIDs.formUnion(validIDs)

        var historyIDsToUpdate = validIDs
        for index in history.indices.reversed() {
            let itemID = history[index].item.id
            guard historyIDsToUpdate.remove(itemID) != nil else {
                continue
            }
            history[index] = PhotoDecisionRecord(
                item: allItemsByID[itemID] ?? history[index].item,
                decision: .keep
            )
            if historyIDsToUpdate.isEmpty {
                break
            }
        }

        keptCount = keptIDs.count
        saveProgressImmediately()
    }

    func reviewKeptPhotosAgain() {
        guard canReadLibrary,
              isProgressPersistenceAvailable,
              !isDeletingPhotos else {
            return
        }

        pendingKeptReviewReset = true
        UserDefaults.standard.set(
            true,
            forKey: Self.pendingKeptReviewResetDefaultsKey
        )
        hasLoadedLibrary = false

        if isLoadingLibrary {
            needsReloadAfterCurrentLoad = true
        } else {
            loadLibrary()
        }
    }

    func refreshForNewPhotos() {
        guard canReadLibrary, !isDeletingPhotos else { return }
        requestLibraryReload()
    }

    func showProgressResetPrompt() {
        guard canResetProgress else { return }
        errorMessage = PhotoProgressLoadResult.resetMessage
    }

    func resetUnreadableProgress() {
        guard canResetProgress, !isDeletingPhotos else { return }
        guard progressFile.reset() else {
            errorMessage = "本地整理记录暂时无法重置。原文件已保留备份，请确认设备储存空间充足后重新打开 App 再试。"
            return
        }

        progressSaveTask?.cancel()
        progressSaveTask = nil
        libraryLoadGeneration += 1
        libraryChangeReloadTask?.cancel()
        libraryChangeReloadTask = nil
        needsReloadAfterCurrentLoad = false
        needsReloadAfterDeletion = false
        isLoadingLibrary = false
        hasLoadedLibrary = false

        keptIDs.removeAll()
        pendingDeletionIDs.removeAll()
        deck.removeAll()
        currentIndex = 0
        allItemsByID.removeAll()
        history.removeAll()
        keptCount = 0
        pendingKeptReviewReset = false
        shouldClearPersistedKeptReviewIntentAfterSave = false
        UserDefaults.standard.removeObject(
            forKey: Self.pendingKeptReviewResetDefaultsKey
        )

        isProgressPersistenceAvailable = true
        canResetProgress = false
        errorMessage = nil
        PhotoMediaPipeline.shared.invalidateForLibraryChange()
        libraryRevision &+= 1
        completionMessage = "本地整理记录已重置；系统照片没有被删除。"

        if canReadLibrary {
            loadLibrary()
        }
    }

    func deletePendingPhotos() {
        deletePendingPhotos(withIDs: pendingDeletionIDs)
    }

    func deletePendingPhotos(withIDs requestedIDs: Set<String>) {
        guard isProgressPersistenceAvailable,
              !isLoadingLibrary,
              !isDeletingPhotos else {
            return
        }

        let visibleItemIDs = Set(allItemsByID.keys)
        let identifiers = requestedIDs
            .intersection(pendingDeletionIDs)
            .intersection(visibleItemIDs)
        guard !identifiers.isEmpty else { return }
        guard saveProgressImmediately() else { return }

        let assets = PHAsset.fetchAssets(
            withLocalIdentifiers: Array(identifiers),
            options: nil
        )
        guard assets.count > 0 else {
            completionMessage = "所选照片当前不可用，已刷新待删除列表。"
            requestLibraryReload()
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
                if needsReloadAfterDeletion {
                    needsReloadAfterDeletion = false
                    requestLibraryReload()
                }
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
                needsReloadAfterDeletion = false
                scheduleLibraryReload()
                if saveProgressImmediately() {
                    let unavailableCount =
                        identifiers.count - availableIdentifiers.count
                    if unavailableCount > 0 {
                        completionMessage = "已将 \(availableIdentifiers.count) 个项目移到“最近删除”；另有 \(unavailableCount) 个项目当前不可用。"
                    } else {
                        completionMessage = "已将 \(availableIdentifiers.count) 个项目移到“最近删除”。"
                    }
                } else {
                    errorMessage = "所选照片已移到“最近删除”，但本地整理进度未能保存。已暂停继续整理，请重新打开 App。"
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    @discardableResult
    func saveProgressImmediately() -> Bool {
        guard isProgressPersistenceAvailable else { return false }
        progressSaveTask?.cancel()
        progressSaveTask = nil
        let didSave = progressFile.save(progressSnapshot)
        if didSave {
            clearPersistedKeptReviewIntentIfNeeded()
        } else {
            handleProgressSaveFailure()
        }
        return didSave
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
        guard isProgressPersistenceAvailable,
              progressSaveTask == nil else {
            return
        }

        progressSaveTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 1_200_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }

            self.progressSaveTask = nil
            if self.progressFile.save(self.progressSnapshot) {
                self.clearPersistedKeptReviewIntentIfNeeded()
            } else {
                self.handleProgressSaveFailure()
            }
        }
    }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor [weak self] in
            await PhotoMetadataService.shared.clearCache()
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

        if isDeletingPhotos {
            needsReloadAfterDeletion = true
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
        needsReloadAfterDeletion = false
        hasLoadedLibrary = false
        isLoadingLibrary = false
        deck = []
        currentIndex = 0
        allItemsByID = [:]
        history.removeAll()
        PhotoMediaPipeline.shared.invalidateForLibraryChange()
        libraryRevision &+= 1
    }

    private func clearPersistedKeptReviewIntentIfNeeded() {
        guard shouldClearPersistedKeptReviewIntentAfterSave else { return }
        shouldClearPersistedKeptReviewIntentAfterSave = false
        UserDefaults.standard.removeObject(
            forKey: Self.pendingKeptReviewResetDefaultsKey
        )
    }

    private func handleProgressSaveFailure() {
        guard isProgressPersistenceAvailable else { return }
        isProgressPersistenceAvailable = false
        canResetProgress = false
        progressSaveTask?.cancel()
        progressSaveTask = nil
        errorMessage = "整理进度未能保存。为避免继续产生未保存的记录，已暂停滑动、撤回和更改待删除列表。请确认设备储存空间充足后重新打开 App。"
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

private enum PhotoProgressLoadResult {
    case missing
    case loaded(PersistedPhotoProgress)
    case recovered(PersistedPhotoProgress)
    case unreadable(canReset: Bool)

    static let resetMessage = "本地整理记录无法读取。PhotoSweep 已停止写入以避免覆盖原记录。你可以重置本地整理记录后继续；这只会清空 PhotoSweep 中的保留和待删除记录，不会删除系统照片。"

    var progress: PersistedPhotoProgress {
        switch self {
        case .missing, .unreadable:
            PersistedPhotoProgress()
        case .loaded(let progress), .recovered(let progress):
            progress
        }
    }

    var allowsWrites: Bool {
        if case .unreadable = self {
            return false
        }
        return true
    }

    var canReset: Bool {
        guard case .unreadable(let canReset) = self else {
            return false
        }
        return canReset
    }

    var userMessage: String? {
        guard case .unreadable(let canReset) = self else { return nil }
        return canReset
            ? Self.resetMessage
            : "整理记录暂时无法读取。为避免覆盖原记录，本次不会保存新的整理进度，请重新打开 App 后再试。"
    }

    var recoveryMessage: String? {
        guard case .recovered = self else { return nil }
        return "已从本地备份恢复整理记录。备份可能不包含部分最近的整理结果，你可能需要重新整理这些照片。"
    }
}

private struct PhotoProgressFile: Sendable {
    private let fileURL: URL?
    private let backupURL: URL?

    init() {
        let fileManager = FileManager.default
        guard let baseURL = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            fileURL = nil
            backupURL = nil
            return
        }
        let directoryURL = baseURL.appendingPathComponent(
            "PhotoSweep",
            isDirectory: true
        )
        do {
            try fileManager.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true
            )
            fileURL = directoryURL.appendingPathComponent(
                "review-progress.json"
            )
            backupURL = directoryURL.appendingPathComponent(
                "review-progress.backup.json"
            )
        } catch {
            fileURL = nil
            backupURL = nil
        }
    }

    func load() -> PhotoProgressLoadResult {
        guard let fileURL, let backupURL else {
            return .unreadable(canReset: false)
        }

        let fileManager = FileManager.default
        let primaryExists = fileManager.fileExists(atPath: fileURL.path)
        let backupExists = fileManager.fileExists(atPath: backupURL.path)

        if !primaryExists {
            guard backupExists else { return .missing }
            guard let backup = decodedProgress(at: backupURL) else {
                return .unreadable(canReset: true)
            }
            do {
                try backup.data.write(to: fileURL, options: .atomic)
                return .recovered(backup.progress)
            } catch {
                return .unreadable(canReset: false)
            }
        }

        if let primary = decodedProgress(at: fileURL) {
            return .loaded(primary.progress)
        }

        guard let backup = decodedProgress(at: backupURL) else {
            return .unreadable(canReset: true)
        }

        guard archiveUnreadablePrimary(at: fileURL) else {
            return .unreadable(canReset: false)
        }

        do {
            try backup.data.write(to: fileURL, options: .atomic)
            return .recovered(backup.progress)
        } catch {
            return .unreadable(canReset: false)
        }
    }

    func save(_ progress: PersistedPhotoProgress) -> Bool {
        guard let fileURL, let backupURL else {
            return false
        }

        do {
            let newData = try JSONEncoder().encode(progress)
            let fileManager = FileManager.default

            if fileManager.fileExists(atPath: fileURL.path) {
                guard let current = decodedProgress(at: fileURL) else {
                    return false
                }
                try current.data.write(to: backupURL, options: .atomic)
            } else if !fileManager.fileExists(atPath: backupURL.path) {
                try newData.write(to: backupURL, options: .atomic)
            }

            try newData.write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func reset() -> Bool {
        guard let fileURL, let backupURL else {
            return false
        }

        do {
            let fileManager = FileManager.default
            if fileManager.fileExists(atPath: fileURL.path) {
                try archiveCopy(
                    of: fileURL,
                    label: "reset-primary"
                )
            }
            if fileManager.fileExists(atPath: backupURL.path) {
                try archiveCopy(
                    of: backupURL,
                    label: "reset-backup"
                )
            }

            let emptyData = try JSONEncoder().encode(
                PersistedPhotoProgress()
            )
            try emptyData.write(to: backupURL, options: .atomic)
            try emptyData.write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func decodedProgress(
        at url: URL
    ) -> (data: Data, progress: PersistedPhotoProgress)? {
        guard let data = try? Data(contentsOf: url),
              let progress = try? JSONDecoder().decode(
                PersistedPhotoProgress.self,
                from: data
              ) else {
            return nil
        }
        return (data, progress)
    }

    private func archiveUnreadablePrimary(at url: URL) -> Bool {
        do {
            try archiveCopy(of: url, label: "unreadable-primary")
            return true
        } catch {
            return false
        }
    }

    private func archiveCopy(of url: URL, label: String) throws {
        let archiveURL = url
            .deletingLastPathComponent()
            .appendingPathComponent(
                "review-progress.\(label)-\(UUID().uuidString).json"
            )
        try FileManager.default.copyItem(
            at: url,
            to: archiveURL
        )
    }
}
