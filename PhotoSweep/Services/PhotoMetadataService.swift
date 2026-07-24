import CoreGraphics
import Foundation
import ImageIO
import Photos

actor PhotoMetadataService {
    static let shared = PhotoMetadataService()

    private var cache: [String: PhotoMetadata] = [:]

    func metadata(for item: PhotoDeckItem) async -> PhotoMetadata {
        if let cached = cache[item.id] {
            return cached
        }

        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [item.id], options: nil)
        guard let asset = fetchResult.firstObject else {
            return emptyMetadata(for: item)
        }

        let properties = await requestProperties(for: asset)

        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = properties?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let location = asset.location

        let metadata = PhotoMetadata(
            creationDate: asset.creationDate ?? item.creationDate,
            latitude: location?.coordinate.latitude,
            longitude: location?.coordinate.longitude,
            cameraMake: stringValue(tiff?[kCGImagePropertyTIFFMake]),
            cameraModel: stringValue(tiff?[kCGImagePropertyTIFFModel]),
            lensModel: stringValue(exif?[kCGImagePropertyExifLensModel]),
            aperture: numberValue(exif?[kCGImagePropertyExifFNumber]),
            exposureTime: numberValue(exif?[kCGImagePropertyExifExposureTime]),
            iso: isoValue(exif?[kCGImagePropertyExifISOSpeedRatings]),
            focalLength: numberValue(exif?[kCGImagePropertyExifFocalLength]),
            exposureBias: numberValue(exif?[kCGImagePropertyExifExposureBiasValue]),
            width: asset.pixelWidth,
            height: asset.pixelHeight,
            filename: item.originalFilename
        )

        cache[item.id] = metadata
        return metadata
    }

    private func requestProperties(for asset: PHAsset) async -> [CFString: Any]? {
        await withCheckedContinuation { continuation in
            let options = PHContentEditingInputRequestOptions()
            options.isNetworkAccessAllowed = true
            options.canHandleAdjustmentData = { _ in false }

            asset.requestContentEditingInput(with: options) { input, _ in
                guard let url = input?.fullSizeImageURL,
                      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let properties = CGImageSourceCopyPropertiesAtIndex(
                        source,
                        0,
                        nil
                      ) as? [CFString: Any] else {
                    continuation.resume(returning: nil)
                    return
                }

                continuation.resume(returning: properties)
            }
        }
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

    private func numberValue(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }

    private func stringValue(_ value: Any?) -> String? {
        value as? String
    }

    private func isoValue(_ value: Any?) -> Int? {
        if let values = value as? [NSNumber] {
            return values.first?.intValue
        }
        return (value as? NSNumber)?.intValue
    }
}
