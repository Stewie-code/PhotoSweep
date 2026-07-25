import Photos
import PhotosUI
import SwiftUI
import UIKit

struct PhotoMediaView: View {
    let item: PhotoDeckItem
    let libraryRevision: Int
    let automaticallyPlaysLivePhoto: Bool

    @StateObject private var loader = PhotoMediaLoader()

    var body: some View {
        ZStack {
            Color.black

            if let livePhoto = loader.livePhoto {
                LivePhotoPlayerView(
                    livePhoto: livePhoto,
                    assetID: item.id,
                    automaticallyPlays: automaticallyPlaysLivePhoto
                )
            } else if let image = loader.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else if loader.didFail {
                VStack(spacing: 12) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.title)
                    Text("照片加载失败")
                        .font(.caption)
                    Button("重新加载") {
                        loader.retry(item: item)
                    }
                    .buttonStyle(.bordered)
                }
                .foregroundStyle(.white)
            } else {
                ProgressView()
                    .tint(.white)
            }

            if loader.didFail,
               loader.image != nil || loader.livePhoto != nil {
                Button {
                    loader.retry(item: item)
                } label: {
                    Label("完整原件加载失败，点此重试", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 16)
            }
        }
        .task(
            id: PhotoAssetTaskID(
                assetID: item.id,
                libraryRevision: libraryRevision
            )
        ) {
            loader.load(item: item)
        }
        .onDisappear {
            loader.cancel()
        }
    }
}

@MainActor
private final class PhotoMediaLoader: ObservableObject {
    @Published var image: UIImage?
    @Published var livePhoto: PHLivePhoto?
    @Published var didFail = false

    private var observation: PhotoMediaPipeline.Observation?
    private var itemID: String?

    func load(item: PhotoDeckItem) {
        cancel()
        image = nil
        livePhoto = nil
        didFail = false
        itemID = item.id

        observation = PhotoMediaPipeline.shared.observe(item: item) { [weak self] update in
            guard self?.itemID == item.id else { return }
            switch update {
            case .media(.image(let image)):
                self?.didFail = false
                self?.image = image
            case .media(.livePhoto(let livePhoto)):
                self?.didFail = false
                self?.livePhoto = livePhoto
            case .failure:
                self?.didFail = true
            }
        }
    }

    func retry(item: PhotoDeckItem) {
        guard itemID == item.id else {
            load(item: item)
            return
        }
        didFail = false
        PhotoMediaPipeline.shared.retry(item: item)
    }

    func cancel() {
        if let observation {
            PhotoMediaPipeline.shared.removeObservation(observation)
        }
        observation = nil
        itemID = nil
        image = nil
        livePhoto = nil
        didFail = false
    }
}

private struct PhotoAssetTaskID: Equatable {
    let assetID: String
    let libraryRevision: Int
}

@MainActor
final class PhotoMediaPipeline {
    static let shared = PhotoMediaPipeline()
    nonisolated static let preheatItemCount = 20
    private static let retainedFullMediaCount = 2
    private static let preheatDimensionScale: CGFloat = 0.5

    struct Observation {
        fileprivate let itemID: String
        fileprivate let id: UUID
    }

    fileprivate enum Media {
        case image(UIImage)
        case livePhoto(PHLivePhoto)
    }

    fileprivate enum Update {
        case media(Media)
        case failure
    }

    private struct RequestState {
        let generation: UUID
        var requestID: PHImageRequestID
    }

    private struct Subscription {
        let onUpdate: (Update) -> Void
    }

    private let imageManager = PHCachingImageManager()
    private var cache: [String: Media] = [:]
    private var requests: [String: RequestState] = [:]
    private var subscriptions: [String: [UUID: Subscription]] = [:]
    private var failedItemIDs: Set<String> = []
    private var retainedItemIDs: Set<String> = []
    private var preheatedAssets: [String: PHAsset] = [:]
    private var memoryWarningObserver: NSObjectProtocol?
    private let preheatOptions: PHImageRequestOptions = {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        return options
    }()

    private init() {
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.releaseMemory()
            }
        }
    }

    func prepare(items: [PhotoDeckItem]) {
        updateImagePreheating(items: items)

        // Photos manages the 20-item lightweight cache. The app itself only
        // strongly retains full media for the visible item and its successor.
        let mediaItems = Array(items.prefix(Self.retainedFullMediaCount))
        let newItemIDs = Set(mediaItems.map(\.id))
        retainedItemIDs = newItemIDs
        let observedItemIDs = Set(
            subscriptions.compactMap { itemID, itemSubscriptions in
                itemSubscriptions.isEmpty ? nil : itemID
            }
        )
        let requiredItemIDs = newItemIDs.union(observedItemIDs)

        let cachedItemIDsToRemove = cache.keys.filter {
            !requiredItemIDs.contains($0)
        }
        for itemID in cachedItemIDsToRemove {
            cache.removeValue(forKey: itemID)
        }

        let requestedItemIDsToRemove = requests.keys.filter {
            !requiredItemIDs.contains($0)
        }
        for itemID in requestedItemIDsToRemove {
            guard let request = requests.removeValue(forKey: itemID) else {
                continue
            }
            imageManager.cancelImageRequest(request.requestID)
        }

        failedItemIDs.formIntersection(requiredItemIDs)

        for item in mediaItems
        where cache[item.id] == nil
            && requests[item.id] == nil
            && !failedItemIDs.contains(item.id) {
            startRequest(for: item)
        }
    }

    func suspend() {
        updateImagePreheating(items: [])
        retainedItemIDs.removeAll()
        let observedItemIDs = Set(
            subscriptions.compactMap { itemID, itemSubscriptions in
                itemSubscriptions.isEmpty ? nil : itemID
            }
        )
        for itemID in cache.keys where !observedItemIDs.contains(itemID) {
            cache.removeValue(forKey: itemID)
        }

        let requestsToCancel = Array(requests.values)
        requests.removeAll()
        for request in requestsToCancel {
            imageManager.cancelImageRequest(request.requestID)
        }
    }

    func invalidateForLibraryChange() {
        updateImagePreheating(items: [])
        retainedItemIDs.removeAll()
        cache.removeAll()
        failedItemIDs.removeAll()

        let requestsToCancel = Array(requests.values)
        requests.removeAll()
        for request in requestsToCancel {
            imageManager.cancelImageRequest(request.requestID)
        }
    }

    fileprivate func observe(
        item: PhotoDeckItem,
        onUpdate: @escaping (Update) -> Void
    ) -> Observation {
        let observation = Observation(itemID: item.id, id: UUID())
        subscriptions[item.id, default: [:]][observation.id] = Subscription(
            onUpdate: onUpdate
        )

        if let cachedMedia = cache[item.id] {
            onUpdate(.media(cachedMedia))
        } else if failedItemIDs.contains(item.id) {
            onUpdate(.failure)
        } else if requests[item.id] == nil {
            startRequest(for: item)
        }

        return observation
    }

    fileprivate func removeObservation(_ observation: Observation) {
        subscriptions[observation.itemID]?.removeValue(forKey: observation.id)
        if subscriptions[observation.itemID]?.isEmpty == true {
            subscriptions.removeValue(forKey: observation.itemID)
        }

        guard !retainedItemIDs.contains(observation.itemID) else { return }
        cache.removeValue(forKey: observation.itemID)
        failedItemIDs.remove(observation.itemID)
        if let request = requests.removeValue(forKey: observation.itemID) {
            imageManager.cancelImageRequest(request.requestID)
        }
    }

    fileprivate func retry(item: PhotoDeckItem) {
        failedItemIDs.remove(item.id)
        cache.removeValue(forKey: item.id)
        if let request = requests.removeValue(forKey: item.id) {
            imageManager.cancelImageRequest(request.requestID)
        }
        startRequest(for: item)
    }

    private func startRequest(for item: PhotoDeckItem) {
        guard requests[item.id] == nil, cache[item.id] == nil else { return }

        let asset: PHAsset
        if let preheatedAsset = preheatedAssets[item.id] {
            asset = preheatedAsset
        } else {
            let fetchResult = PHAsset.fetchAssets(
                withLocalIdentifiers: [item.id],
                options: nil
            )
            guard let fetchedAsset = fetchResult.firstObject else {
                failRequest(for: item.id)
                return
            }
            asset = fetchedAsset
        }

        let generation = UUID()
        requests[item.id] = RequestState(
            generation: generation,
            requestID: PHInvalidImageRequestID
        )

        let requestID: PHImageRequestID
        if item.isLivePhoto {
            let options = PHLivePhotoRequestOptions()
            // A degraded Live Photo does not contain everything required for
            // playback. Waiting for the final result avoids replacing the
            // resource while the user's first press is in progress.
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true

            requestID = imageManager.requestLivePhoto(
                for: asset,
                targetSize: mediaTargetSize,
                contentMode: .aspectFit,
                options: options
            ) { [weak self] livePhoto, info in
                Task { @MainActor in
                    self?.handleResult(
                        itemID: item.id,
                        generation: generation,
                        media: livePhoto.map(Media.livePhoto),
                        info: info
                    )
                }
            }
        } else {
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true

            requestID = imageManager.requestImage(
                for: asset,
                targetSize: mediaTargetSize,
                contentMode: .aspectFit,
                options: options
            ) { [weak self] image, info in
                Task { @MainActor in
                    self?.handleResult(
                        itemID: item.id,
                        generation: generation,
                        media: image.map(Media.image),
                        info: info
                    )
                }
            }
        }

        guard var request = requests[item.id],
              request.generation == generation else {
            imageManager.cancelImageRequest(requestID)
            return
        }
        request.requestID = requestID
        requests[item.id] = request
    }

    private func updateImagePreheating(items: [PhotoDeckItem]) {
        let newItemIDs = Set(items.map(\.id))
        let itemIDsToStop = preheatedAssets.keys.filter {
            !newItemIDs.contains($0)
        }
        let assetsToStop = itemIDsToStop.compactMap {
            preheatedAssets.removeValue(forKey: $0)
        }

        if !assetsToStop.isEmpty {
            imageManager.stopCachingImages(
                for: assetsToStop,
                targetSize: preheatTargetSize,
                contentMode: .aspectFit,
                options: preheatOptions
            )
        }

        let itemIDsToStart = items.map(\.id).filter {
            preheatedAssets[$0] == nil
        }
        guard !itemIDsToStart.isEmpty else { return }

        let fetchResult = PHAsset.fetchAssets(
            withLocalIdentifiers: itemIDsToStart,
            options: nil
        )
        var assetsToStart: [PHAsset] = []
        fetchResult.enumerateObjects { asset, _, _ in
            self.preheatedAssets[asset.localIdentifier] = asset
            assetsToStart.append(asset)
        }

        if !assetsToStart.isEmpty {
            imageManager.startCachingImages(
                for: assetsToStart,
                targetSize: preheatTargetSize,
                contentMode: .aspectFit,
                options: preheatOptions
            )
        }
    }

    private var mediaTargetSize: CGSize {
        CGSize(
            width: UIScreen.main.bounds.width * UIScreen.main.scale,
            height: UIScreen.main.bounds.height * 0.78 * UIScreen.main.scale
        )
    }

    private var preheatTargetSize: CGSize {
        CGSize(
            width: mediaTargetSize.width * Self.preheatDimensionScale,
            height: mediaTargetSize.height * Self.preheatDimensionScale
        )
    }

    private func releaseMemory() {
        cache.removeAll()

        if !preheatedAssets.isEmpty {
            imageManager.stopCachingImagesForAllAssets()
            preheatedAssets.removeAll()
        }

        let unobservedItemIDs = requests.compactMap { itemID, request in
            subscriptions[itemID]?.isEmpty == false ? nil : itemID
        }
        for itemID in unobservedItemIDs {
            guard let request = requests.removeValue(forKey: itemID) else { continue }
            imageManager.cancelImageRequest(request.requestID)
        }
    }

    private func handleResult(
        itemID: String,
        generation: UUID,
        media: Media?,
        info: [AnyHashable: Any]?
    ) {
        guard let request = requests[itemID],
              request.generation == generation else { return }

        let wasCancelled = (info?[PHImageCancelledKey] as? Bool) == true
        let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) == true
        let hasError = info?[PHImageErrorKey] != nil

        if wasCancelled || hasError {
            requests.removeValue(forKey: itemID)
            if cache[itemID] == nil {
                failRequest(for: itemID)
            }
            return
        }

        if let media {
            let canDeliverMedia: Bool
            switch media {
            case .livePhoto:
                // Defensively ignore incomplete Live Photos even when the
                // request asks Photos for a single high-quality result.
                canDeliverMedia = !isDegraded
            case .image:
                canDeliverMedia = true
            }

            if canDeliverMedia {
                if !isDegraded,
                   retainedItemIDs.contains(itemID)
                    || subscriptions[itemID]?.isEmpty == false {
                    cache[itemID] = media
                }
                failedItemIDs.remove(itemID)
                notify(.media(media), for: itemID)
            }
        }

        if isDegraded {
            return
        } else {
            requests.removeValue(forKey: itemID)
            if media == nil && cache[itemID] == nil {
                failRequest(for: itemID)
            }
        }
    }

    private func failRequest(for itemID: String) {
        failedItemIDs.insert(itemID)
        notify(.failure, for: itemID)
    }

    private func notify(_ update: Update, for itemID: String) {
        guard let itemSubscriptions = subscriptions[itemID] else { return }
        for subscription in itemSubscriptions.values {
            subscription.onUpdate(update)
        }
    }
}

private struct LivePhotoPlayerView: UIViewRepresentable {
    let livePhoto: PHLivePhoto
    let assetID: String
    let automaticallyPlays: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> AutoPlayingLivePhotoView {
        let view = AutoPlayingLivePhotoView()
        view.contentMode = .scaleAspectFit
        view.isMuted = false
        view.delegate = view
        return view
    }

    func updateUIView(
        _ view: AutoPlayingLivePhotoView,
        context: Context
    ) {
        if context.coordinator.lastAssetID != assetID
            || context.coordinator.lastLivePhoto !== livePhoto {
            context.coordinator.lastAssetID = assetID
            context.coordinator.lastLivePhoto = livePhoto
            view.present(
                livePhoto,
                automaticallyPlay: automaticallyPlays
            )
        }
    }

    static func dismantleUIView(
        _ view: AutoPlayingLivePhotoView,
        coordinator: Coordinator
    ) {
        view.stopAndClear()
        coordinator.lastAssetID = nil
        coordinator.lastLivePhoto = nil
    }

    final class Coordinator {
        var lastAssetID: String?
        var lastLivePhoto: PHLivePhoto?
    }
}

@MainActor
private final class AutoPlayingLivePhotoView:
    PHLivePhotoView,
    PHLivePhotoViewDelegate
{
    private var playbackGeneration = 0
    private var shouldStartAutomatically = false
    private var didBeginAutomaticPlayback = false
    private var automaticPlaybackTask: Task<Void, Never>?

    func present(
        _ livePhoto: PHLivePhoto,
        automaticallyPlay: Bool
    ) {
        guard self.livePhoto !== livePhoto else { return }

        automaticPlaybackTask?.cancel()
        automaticPlaybackTask = nil
        stopPlayback()
        self.livePhoto = livePhoto
        playbackGeneration &+= 1
        shouldStartAutomatically = automaticallyPlay
        didBeginAutomaticPlayback = false
        if automaticallyPlay {
            startAutomaticPlaybackIfReady()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()

        if window == nil {
            automaticPlaybackTask?.cancel()
            automaticPlaybackTask = nil
            playbackGeneration &+= 1
            stopPlayback()
        } else {
            startAutomaticPlaybackIfReady()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        startAutomaticPlaybackIfReady()
    }

    func stopAndClear() {
        automaticPlaybackTask?.cancel()
        automaticPlaybackTask = nil
        shouldStartAutomatically = false
        didBeginAutomaticPlayback = false
        playbackGeneration &+= 1
        stopPlayback()
        livePhoto = nil
        delegate = nil
    }

    func livePhotoView(
        _ livePhotoView: PHLivePhotoView,
        willBeginPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle
    ) {
        guard playbackStyle == .full else { return }
        didBeginAutomaticPlayback = true
        shouldStartAutomatically = false
    }

    private func startAutomaticPlaybackIfReady() {
        guard shouldStartAutomatically,
              automaticPlaybackTask == nil,
              window != nil,
              !bounds.isEmpty else {
            return
        }

        let expectedGeneration = playbackGeneration
        automaticPlaybackTask = Task { @MainActor [weak self] in
            let attemptDelays: [Duration] = [
                .milliseconds(80),
                .milliseconds(180)
            ]

            for delay in attemptDelays {
                try? await Task.sleep(for: delay)

                guard !Task.isCancelled,
                      let self,
                      self.playbackGeneration == expectedGeneration else {
                    return
                }

                guard self.shouldStartAutomatically,
                      self.window != nil,
                      !self.bounds.isEmpty else {
                    self.automaticPlaybackTask = nil
                    return
                }

                self.startPlayback(with: .full)
                if self.didBeginAutomaticPlayback {
                    self.automaticPlaybackTask = nil
                    return
                }

                // If Photos has not reported playback beginning, give its
                // internal player a moment and then make one final attempt.
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled,
                      self.playbackGeneration == expectedGeneration else {
                    return
                }
                if self.didBeginAutomaticPlayback {
                    self.automaticPlaybackTask = nil
                    return
                }
            }

            guard let self,
                  self.playbackGeneration == expectedGeneration else {
                return
            }
            self.shouldStartAutomatically = false
            self.automaticPlaybackTask = nil
        }
    }
}

struct PhotoThumbnailView: View {
    let item: PhotoDeckItem
    let libraryRevision: Int
    let size: CGSize
    let actionAccessibilityLabel: String
    let actionAccessibilityValue: String
    let actionAccessibilityHint: String
    let onSelect: () -> Void

    @State private var image: UIImage?
    @State private var didFail = false
    @State private var isRetrying = false
    @State private var requestID: PHImageRequestID?
    @State private var requestGeneration = 0

    var body: some View {
        ZStack {
            Button {
                onSelect()
            } label: {
                ZStack {
                    Color.white.opacity(0.06)

                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else if didFail {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                            .tint(.secondary)
                    }
                }
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(actionAccessibilityLabel)
            .accessibilityValue(actionAccessibilityValue)
            .accessibilityHint(actionAccessibilityHint)

            if didFail {
                Button {
                    isRetrying = true
                    loadThumbnail()
                } label: {
                    ViewThatFits {
                        Label("重试", systemImage: "arrow.clockwise")
                        Image(systemName: "arrow.clockwise")
                    }
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(.black.opacity(0.66), in: Capsule())
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .buttonStyle(.plain)
                .accessibilityLabel("重新加载照片缩略图")
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .task(
            id: PhotoAssetTaskID(
                assetID: item.id,
                libraryRevision: libraryRevision
            )
        ) {
            isRetrying = false
            loadThumbnail()
        }
        .onDisappear {
            cancelThumbnailRequest()
            image = nil
            didFail = false
            isRetrying = false
        }
    }

    private func loadThumbnail() {
        cancelThumbnailRequest()
        image = nil
        didFail = false
        let generation = requestGeneration
        let requestedAssetID = item.id

        let result = PHAsset.fetchAssets(
            withLocalIdentifiers: [requestedAssetID],
            options: nil
        )
        guard let asset = result.firstObject else {
            didFail = true
            isRetrying = false
            return
        }

        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true

        let newRequestID = PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(
                width: size.width * UIScreen.main.scale,
                height: size.height * UIScreen.main.scale
            ),
            contentMode: .aspectFill,
            options: options
        ) { loadedImage, info in
            Task { @MainActor in
                guard requestGeneration == generation,
                      item.id == requestedAssetID else {
                    return
                }

                let wasCancelled =
                    (info?[PHImageCancelledKey] as? NSNumber)?.boolValue
                    == true
                let isDegraded =
                    (info?[PHImageResultIsDegradedKey] as? NSNumber)?
                    .boolValue == true
                let hasError = info?[PHImageErrorKey] != nil

                if let loadedImage {
                    image = loadedImage
                    didFail = false
                    isRetrying = false
                }

                if wasCancelled || hasError {
                    requestID = nil
                    didFail = image == nil
                    isRetrying = false
                    return
                }

                if !isDegraded {
                    requestID = nil
                    isRetrying = false
                    if loadedImage == nil && image == nil {
                        didFail = true
                    }
                }
            }
        }

        if requestGeneration == generation {
            requestID = newRequestID
        } else {
            PHImageManager.default().cancelImageRequest(newRequestID)
        }
    }

    private func cancelThumbnailRequest() {
        requestGeneration &+= 1
        if let requestID {
            PHImageManager.default().cancelImageRequest(requestID)
        }
        requestID = nil
    }
}
