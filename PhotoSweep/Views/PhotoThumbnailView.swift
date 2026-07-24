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

    private let imageManager = PHImageManager.default()
    private var requestID: PHImageRequestID?

    func load(item: PhotoDeckItem) {
        cancel()
        image = nil
        livePhoto = nil

        let result = PHAsset.fetchAssets(withLocalIdentifiers: [item.id], options: nil)
        guard let asset = result.firstObject else { return }

        let targetSize = CGSize(
            width: UIScreen.main.bounds.width * UIScreen.main.scale,
            height: UIScreen.main.bounds.height * 0.78 * UIScreen.main.scale
        )

        if item.isLivePhoto {
            let options = PHLivePhotoRequestOptions()
            options.deliveryMode = .opportunistic
            options.isNetworkAccessAllowed = true

            requestID = imageManager.requestLivePhoto(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFit,
                options: options
            ) { [weak self] livePhoto, info in
                guard let livePhoto else { return }
                let cancelled = (info?[PHImageCancelledKey] as? Bool) == true
                guard !cancelled else { return }

                Task { @MainActor in
                    self?.livePhoto = livePhoto
                }
            }
        } else {
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true

            requestID = imageManager.requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFit,
                options: options
            ) { [weak self] image, info in
                guard let image else { return }
                let cancelled = (info?[PHImageCancelledKey] as? Bool) == true
                guard !cancelled else { return }

                Task { @MainActor in
                    self?.image = image
                }
            }
        }
    }

    func cancel() {
        if let requestID {
            imageManager.cancelImageRequest(requestID)
        }
        requestID = nil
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
