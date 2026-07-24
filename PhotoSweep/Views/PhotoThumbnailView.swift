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
            } else {
                ProgressView()
                    .tint(.white)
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

    private var observation: PhotoMediaPipeline.Observation?
    private var itemID: String?

    func load(item: PhotoDeckItem) {
        cancel()
        image = nil
        livePhoto = nil
        itemID = item.id

        observation = PhotoMediaPipeline.shared.observe(item: item) { [weak self] media in
            guard self?.itemID == item.id else { return }
            switch media {
            case .image(let image):
                self?.image = image
            case .livePhoto(let livePhoto):
                self?.livePhoto = livePhoto
            }
        }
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

    private struct RequestState {
        let generation: UUID
        var requestID: PHImageRequestID
        var observers: [UUID: (Media) -> Void]
    }

    private let imageManager = PHCachingImageManager()
    private var cache: [String: Media] = [:]
    private var requests: [String: RequestState] = [:]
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

        let cachedItemIDsToRemove = cache.keys.filter {
            !newItemIDs.contains($0)
        }
        for itemID in cachedItemIDsToRemove {
            cache.removeValue(forKey: itemID)
        }

        let requestedItemIDsToRemove = requests.keys.filter {
            !newItemIDs.contains($0)
        }
        for itemID in requestedItemIDsToRemove {
            guard let request = requests[itemID] else { continue }
            imageManager.cancelImageRequest(request.requestID)
            requests.removeValue(forKey: itemID)
        }

        for item in mediaItems where cache[item.id] == nil && requests[item.id] == nil {
            startRequest(for: item)
        }
    }

    fileprivate func observe(
        item: PhotoDeckItem,
        onUpdate: @escaping (Media) -> Void
    ) -> Observation {
        let observation = Observation(itemID: item.id, id: UUID())

        if let cachedMedia = cache[item.id] {
            onUpdate(cachedMedia)
        }

        if var request = requests[item.id] {
            request.observers[observation.id] = onUpdate
            requests[item.id] = request
        } else if cache[item.id] == nil {
            startRequest(
                for: item,
                observers: [observation.id: onUpdate]
            )
        }

        return observation
    }

    fileprivate func removeObservation(_ observation: Observation) {
        guard var request = requests[observation.itemID] else { return }
        request.observers.removeValue(forKey: observation.id)
        requests[observation.itemID] = request
    }

    private func startRequest(
        for item: PhotoDeckItem,
        observers: [UUID: (Media) -> Void] = [:]
    ) {
        let asset: PHAsset
        if let preheatedAsset = preheatedAssets[item.id] {
            asset = preheatedAsset
        } else {
            let fetchResult = PHAsset.fetchAssets(
                withLocalIdentifiers: [item.id],
                options: nil
            )
            guard let fetchedAsset = fetchResult.firstObject else { return }
            asset = fetchedAsset
        }

        let generation = UUID()
        requests[item.id] = RequestState(
            generation: generation,
            requestID: PHInvalidImageRequestID,
            observers: observers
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
            request.observers.isEmpty ? itemID : nil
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

        if wasCancelled {
            requests.removeValue(forKey: itemID)
            return
        }

        if let media {
            if retainedItemIDs.contains(itemID) || !request.observers.isEmpty {
                cache[itemID] = media
            }
            for observer in request.observers.values {
                observer(media)
            }
        }

        if isDegraded {
            requests[itemID] = request
        } else {
            requests.removeValue(forKey: itemID)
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

        if context.coordinator.lastAssetID != assetID {
            context.coordinator.lastAssetID = assetID
            DispatchQueue.main.async {
                view.startPlayback(with: .hint)
            }
        }
    }

    final class Coordinator {
        var lastAssetID: String?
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
