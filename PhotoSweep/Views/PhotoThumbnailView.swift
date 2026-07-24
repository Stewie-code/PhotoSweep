import Photos
import PhotosUI
import SwiftUI
import UIKit

struct PhotoMediaView: View {
    let item: PhotoDeckItem

    @StateObject private var loader = PhotoMediaLoader()

    var body: some View {
        ZStack {
            Color.black

            if let livePhoto = loader.livePhoto {
                LivePhotoPlayerView(livePhoto: livePhoto, assetID: item.id)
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
        .task(id: item.id) {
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
    }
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
            options.deliveryMode = .opportunistic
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
            if !isDegraded,
               retainedItemIDs.contains(itemID)
                || subscriptions[itemID]?.isEmpty == false {
                cache[itemID] = media
            }
            failedItemIDs.remove(itemID)
            notify(.media(media), for: itemID)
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

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> PHLivePhotoView {
        let view = PHLivePhotoView()
        view.contentMode = .scaleAspectFit
        view.isMuted = false
        return view
    }

    func updateUIView(_ view: PHLivePhotoView, context: Context) {
        view.livePhoto = livePhoto

        if context.coordinator.lastAssetID != assetID
            || context.coordinator.lastLivePhoto !== livePhoto {
            context.coordinator.lastAssetID = assetID
            context.coordinator.lastLivePhoto = livePhoto
            DispatchQueue.main.async {
                view.startPlayback(with: .hint)
            }
        }
    }

    final class Coordinator {
        var lastAssetID: String?
        var lastLivePhoto: PHLivePhoto?
    }
}

struct PhotoThumbnailView: View {
    let assetID: String
    let size: CGSize

    @State private var image: UIImage?
    @State private var requestID: PHImageRequestID?

    var body: some View {
        ZStack {
            Color.white.opacity(0.06)

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ProgressView()
                    .tint(.secondary)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .task(id: assetID) {
            loadThumbnail()
        }
        .onDisappear {
            if let requestID {
                PHImageManager.default().cancelImageRequest(requestID)
            }
        }
    }

    private func loadThumbnail() {
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil)
        guard let asset = result.firstObject else { return }

        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true

        requestID = PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(
                width: size.width * UIScreen.main.scale,
                height: size.height * UIScreen.main.scale
            ),
            contentMode: .aspectFill,
            options: options
        ) { loadedImage, _ in
            if let loadedImage {
                Task { @MainActor in
                    image = loadedImage
                }
            }
        }
    }
}
