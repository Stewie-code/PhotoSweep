import CoreGraphics
import Foundation
import ImageIO
import Photos

actor PhotoMetadataService {
    static let shared = PhotoMetadataService()

    private static let maximumCacheCount = 160
    private var cache: [String: PhotoMetadata] = [:]
    private var cacheOrder: [String] = []
    private var cacheGeneration = 0

    func metadata(for item: PhotoDeckItem) async -> PhotoMetadataLoadResult {
        if let cached = cache[item.id] {
            touchCacheEntry(for: item.id)
            return PhotoMetadataLoadResult(
                metadata: cached,
                shouldRetry: false
            )
        }

        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [item.id], options: nil)
        guard let asset = fetchResult.firstObject else {
            return PhotoMetadataLoadResult(
                metadata: emptyMetadata(for: item),
                shouldRetry: false
            )
        }

        let requestCacheGeneration = cacheGeneration
        switch await requestEXIFSnapshot(for: asset) {
        case .success(let snapshot):
            guard !Task.isCancelled else {
                return PhotoMetadataLoadResult(
                    metadata: nil,
                    shouldRetry: false
                )
            }
            let metadata = makeMetadata(
                for: item,
                asset: asset,
                exif: snapshot
            )
            if requestCacheGeneration == cacheGeneration {
                cacheMetadata(metadata, for: item.id)
            }
            return PhotoMetadataLoadResult(
                metadata: metadata,
                shouldRetry: false
            )

        case .failed:
            return PhotoMetadataLoadResult(
                metadata: makeMetadata(for: item, asset: asset, exif: nil),
                shouldRetry: true
            )

        case .cancelled:
            return PhotoMetadataLoadResult(
                metadata: makeMetadata(for: item, asset: asset, exif: nil),
                shouldRetry: true
            )
        }
    }

    func clearCache() {
        cacheGeneration &+= 1
        cache.removeAll(keepingCapacity: true)
        cacheOrder.removeAll(keepingCapacity: true)
    }

    private func requestEXIFSnapshot(
        for asset: PHAsset
    ) async -> EXIFPropertyRequestResult {
        let requestState = ContentInputRequestState(asset: asset)

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard requestState.install(continuation) else { return }

                let options = PHContentEditingInputRequestOptions()
                options.isNetworkAccessAllowed = true
                options.canHandleAdjustmentData = { _ in false }
                if #available(iOS 27.0, *) {
                    options.skipsDisplaySizeImage = true
                }

                let requestID = asset.requestContentEditingInput(
                    with: options
                ) { input, info in
                    if (info[PHContentEditingInputCancelledKey] as? NSNumber)?
                        .boolValue == true {
                        requestState.complete(with: .cancelled)
                        return
                    }

                    if info[PHContentEditingInputErrorKey] != nil {
                        requestState.complete(with: .failed)
                        return
                    }

                    guard let url = input?.fullSizeImageURL,
                          let source = CGImageSourceCreateWithURL(
                            url as CFURL,
                            nil
                          ),
                          let properties = CGImageSourceCopyPropertiesAtIndex(
                            source,
                            0,
                            nil
                          ) as? [CFString: Any] else {
                        requestState.complete(with: .failed)
                        return
                    }

                    requestState.complete(
                        with: .success(EXIFSnapshot(properties: properties))
                    )
                }
                requestState.register(requestID: requestID)
            }
        } onCancel: {
            requestState.cancel()
        }
    }

    private func makeMetadata(
        for item: PhotoDeckItem,
        asset: PHAsset,
        exif: EXIFSnapshot?
    ) -> PhotoMetadata {
        let location = asset.location

        return PhotoMetadata(
            creationDate: asset.creationDate ?? item.creationDate,
            latitude: location?.coordinate.latitude,
            longitude: location?.coordinate.longitude,
            cameraMake: exif?.cameraMake,
            cameraModel: exif?.cameraModel,
            lensModel: exif?.lensModel,
            aperture: exif?.aperture,
            exposureTime: exif?.exposureTime,
            iso: exif?.iso,
            focalLength: exif?.focalLength,
            exposureBias: exif?.exposureBias,
            width: asset.pixelWidth,
            height: asset.pixelHeight,
            filename: item.originalFilename
        )
    }

    private func emptyMetadata(for item: PhotoDeckItem) -> PhotoMetadata {
        PhotoMetadata(
            creationDate: item.creationDate,
            latitude: nil,
            longitude: nil,
            cameraMake: nil,
            cameraModel: nil,
            lensModel: nil,
            aperture: nil,
            exposureTime: nil,
            iso: nil,
            focalLength: nil,
            exposureBias: nil,
            width: item.pixelWidth,
            height: item.pixelHeight,
            filename: item.originalFilename
        )
    }

    private func cacheMetadata(_ metadata: PhotoMetadata, for identifier: String) {
        cache[identifier] = metadata
        touchCacheEntry(for: identifier)

        while cacheOrder.count > Self.maximumCacheCount {
            let evictedIdentifier = cacheOrder.removeFirst()
            cache.removeValue(forKey: evictedIdentifier)
        }
    }

    private func touchCacheEntry(for identifier: String) {
        cacheOrder.removeAll { $0 == identifier }
        cacheOrder.append(identifier)
    }
}

struct PhotoMetadataLoadResult: Sendable {
    let metadata: PhotoMetadata?
    let shouldRetry: Bool
}

private enum EXIFPropertyRequestResult: Sendable {
    case success(EXIFSnapshot)
    case failed
    case cancelled
}

private struct EXIFSnapshot: Sendable {
    let cameraMake: String?
    let cameraModel: String?
    let lensModel: String?
    let aperture: Double?
    let exposureTime: Double?
    let iso: Int?
    let focalLength: Double?
    let exposureBias: Double?

    init(properties: [CFString: Any]) {
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]

        cameraMake = tiff?[kCGImagePropertyTIFFMake] as? String
        cameraModel = tiff?[kCGImagePropertyTIFFModel] as? String
        lensModel = exif?[kCGImagePropertyExifLensModel] as? String
        aperture = Self.numberValue(exif?[kCGImagePropertyExifFNumber])
        exposureTime = Self.numberValue(exif?[kCGImagePropertyExifExposureTime])
        iso = Self.isoValue(exif?[kCGImagePropertyExifISOSpeedRatings])
        focalLength = Self.numberValue(exif?[kCGImagePropertyExifFocalLength])
        exposureBias = Self.numberValue(
            exif?[kCGImagePropertyExifExposureBiasValue]
        )
    }

    private static func numberValue(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }

    private static func isoValue(_ value: Any?) -> Int? {
        if let values = value as? [NSNumber] {
            return values.first?.intValue
        }
        return (value as? NSNumber)?.intValue
    }
}

private final class ContentInputRequestState: @unchecked Sendable {
    private let lock = NSLock()
    private let asset: PHAsset
    private var requestID: PHContentEditingInputRequestID?
    private var continuation:
        CheckedContinuation<EXIFPropertyRequestResult, Never>?
    private var isCancelled = false
    private var isFinished = false

    init(asset: PHAsset) {
        self.asset = asset
    }

    func install(
        _ continuation: CheckedContinuation<
            EXIFPropertyRequestResult,
            Never
        >
    ) -> Bool {
        lock.lock()
        if isCancelled || isFinished {
            lock.unlock()
            continuation.resume(returning: .cancelled)
            return false
        }
        self.continuation = continuation
        lock.unlock()
        return true
    }

    func register(requestID: PHContentEditingInputRequestID) {
        lock.lock()
        let shouldCancel = isCancelled
        if !isFinished {
            self.requestID = requestID
        }
        lock.unlock()

        if shouldCancel {
            asset.cancelContentEditingInputRequest(requestID)
        }
    }

    func complete(with result: EXIFPropertyRequestResult) {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        requestID = nil
        let continuation = continuation
        self.continuation = nil
        lock.unlock()

        continuation?.resume(returning: result)
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        let requestID = requestID
        self.requestID = nil
        let continuation = continuation
        self.continuation = nil
        lock.unlock()

        if let requestID {
            asset.cancelContentEditingInputRequest(requestID)
        }
        continuation?.resume(returning: .cancelled)
    }
}
