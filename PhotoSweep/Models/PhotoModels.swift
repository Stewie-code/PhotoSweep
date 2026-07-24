import Foundation

struct PhotoDeckItem: Identifiable, Hashable, Sendable {
    let id: String
    let creationDate: Date?
    let pixelWidth: Int
    let pixelHeight: Int
    let isLivePhoto: Bool
    let isFavorite: Bool
    let originalFilename: String?
}

enum PhotoDeckOrder: String, CaseIterable, Identifiable, Sendable {
    case random
    case newestFirst

    var id: Self { self }

    var title: String {
        switch self {
        case .random:
            "随机顺序"
        case .newestFirst:
            "时间顺序"
        }
    }

    var menuTitle: String {
        switch self {
        case .random:
            "随机顺序"
        case .newestFirst:
            "拍摄时间（最新优先）"
        }
    }

    var systemImage: String {
        switch self {
        case .random:
            "shuffle"
        case .newestFirst:
            "calendar"
        }
    }

    var navigationTitle: String {
        switch self {
        case .random:
            "随机整理"
        case .newestFirst:
            "时间整理"
        }
    }
}

enum PhotoDecision: Sendable {
    case keep
    case delete
}

struct PhotoDecisionRecord: Sendable {
    let item: PhotoDeckItem
    let decision: PhotoDecision
}

struct PhotoMetadata: Equatable, Sendable {
    let creationDate: Date?
    let latitude: Double?
    let longitude: Double?
    let cameraMake: String?
    let cameraModel: String?
    let lensModel: String?
    let aperture: Double?
    let exposureTime: Double?
    let iso: Int?
    let focalLength: Double?
    let exposureBias: Double?
    let width: Int
    let height: Int
    let filename: String?

    var hasCoordinate: Bool {
        latitude != nil && longitude != nil
    }

    var apertureText: String? {
        aperture.map { String(format: "ƒ/%.1f", $0) }
    }

    var shutterText: String? {
        guard let exposureTime, exposureTime > 0 else { return nil }
        if exposureTime >= 1 {
            return String(format: "%.1f 秒", exposureTime)
        }
        return "1/\(Int((1 / exposureTime).rounded())) 秒"
    }

    var isoText: String? {
        iso.map { "ISO \($0)" }
    }

    var focalLengthText: String? {
        focalLength.map { String(format: "%.0f mm", $0) }
    }

    var exposureBiasText: String? {
        exposureBias.map { String(format: "%+.1f EV", $0) }
    }

    var cameraText: String? {
        let components = [cameraMake, cameraModel]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        guard !components.isEmpty else { return nil }
        return components.joined(separator: " ")
    }
}
