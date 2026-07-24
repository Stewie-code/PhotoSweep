import CoreLocation
import MapKit
import SwiftUI

struct PhotoMetadataView: View {
    let item: PhotoDeckItem

    @State private var metadata: PhotoMetadata?
    @State private var showDetails = false

    var body: some View {
        Group {
            if let metadata {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        if let aperture = metadata.apertureText {
                            MetadataChip(text: aperture)
                        }
                        if let shutter = metadata.shutterText {
                            MetadataChip(text: shutter)
                        }
                        if let iso = metadata.isoText {
                            MetadataChip(text: iso)
                        }
                        if let focalLength = metadata.focalLengthText {
                            MetadataChip(text: focalLength)
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)

                    HStack(spacing: 8) {
                        Image(systemName: "camera")
                            .foregroundStyle(Color.accentCyan)
                        Text(metadata.cameraText ?? metadata.lensModel ?? "没有相机 EXIF 信息")
                            .lineLimit(1)
                        Spacer()
                        Button("详细 EXIF") {
                            showDetails = true
                        }
                        .font(.footnote.weight(.semibold))
                    }
                    .font(.footnote)

                    HStack(spacing: 8) {
                        Image(systemName: "mappin.and.ellipse")
                            .foregroundStyle(metadata.hasCoordinate ? Color.accentCyan : .secondary)
                        Text(locationSummary(metadata))
                            .lineLimit(1)
                        Spacer()
                        if item.isLivePhoto {
                            Label("LIVE", systemImage: "livephoto")
                                .font(.caption2.bold())
                                .foregroundStyle(Color.accentCyan)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .sheet(isPresented: $showDetails) {
                    MetadataDetailSheet(item: item, metadata: metadata)
                }
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在读取 EXIF…")
                        .foregroundStyle(.secondary)
                }
                .font(.footnote)
            }
        }
        .task(id: item.id) {
            metadata = nil
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled else { return }
            metadata = await PhotoMetadataService.shared.metadata(for: item)
        }
    }

    private func locationSummary(_ metadata: PhotoMetadata) -> String {
        guard let latitude = metadata.latitude, let longitude = metadata.longitude else {
            return "这张照片没有保存拍摄地点"
        }
        return String(format: "%.5f, %.5f", latitude, longitude)
    }
}

private struct MetadataDetailSheet: View {
    @Environment(\.dismiss) private var dismiss

    let item: PhotoDeckItem
    let metadata: PhotoMetadata

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let coordinate {
                        Map(
                            initialPosition: .region(
                                MKCoordinateRegion(
                                    center: coordinate,
                                    span: MKCoordinateSpan(
                                        latitudeDelta: 0.015,
                                        longitudeDelta: 0.015
                                    )
                                )
                            ),
                            interactionModes: [.pan, .zoom]
                        ) {
                            Marker("拍摄地点", coordinate: coordinate)
                        }
                        .frame(height: 230)
                        .clipShape(RoundedRectangle(cornerRadius: 20))

                        MetadataRow(
                            title: "拍摄坐标",
                            value: String(
                                format: "%.6f, %.6f",
                                coordinate.latitude,
                                coordinate.longitude
                            )
                        )
                    } else {
                        Label("这张照片没有保存 GPS 拍摄地点", systemImage: "location.slash")
                            .foregroundStyle(.secondary)
                            .cardStyle()
                    }

                    VStack(spacing: 0) {
                        if let date = metadata.creationDate {
                            MetadataRow(
                                title: "拍摄时间",
                                value: localizedDate(date)
                            )
                        }
                        MetadataRow(
                            title: "尺寸",
                            value: "\(metadata.width) × \(metadata.height)"
                        )
                        if let filename = metadata.filename {
                            MetadataRow(title: "文件名", value: filename)
                        }
                        if let camera = metadata.cameraText {
                            MetadataRow(title: "相机", value: camera)
                        }
                        if let lens = metadata.lensModel {
                            MetadataRow(title: "镜头", value: lens)
                        }
                        if let aperture = metadata.apertureText {
                            MetadataRow(title: "光圈", value: aperture)
                        }
                        if let shutter = metadata.shutterText {
                            MetadataRow(title: "快门", value: shutter)
                        }
                        if let iso = metadata.isoText {
                            MetadataRow(title: "感光度", value: iso)
                        }
                        if let focalLength = metadata.focalLengthText {
                            MetadataRow(title: "焦距", value: focalLength)
                        }
                        if let bias = metadata.exposureBiasText {
                            MetadataRow(title: "曝光补偿", value: bias)
                        }
                        MetadataRow(
                            title: "照片类型",
                            value: item.isLivePhoto ? "Live Photo" : "静态照片"
                        )
                    }
                    .cardStyle()
                }
                .padding(20)
            }
            .background(Color.appBackground.ignoresSafeArea())
            .navigationTitle("照片信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var coordinate: CLLocationCoordinate2D? {
        guard let latitude = metadata.latitude, let longitude = metadata.longitude else {
            return nil
        }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    private func localizedDate(_ date: Date) -> String {
        date.formatted(
            .dateTime
                .locale(Locale(identifier: "zh_Hans_CN"))
                .year()
                .month(.wide)
                .day()
                .hour(.twoDigits(amPM: .omitted))
                .minute(.twoDigits)
                .second(.twoDigits)
        )
    }
}

private struct MetadataChip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.monospacedDigit().weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.07), in: Capsule())
    }
}

private struct MetadataRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            Text(value)
                .multilineTextAlignment(.trailing)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .layoutPriority(1)
                .textSelection(.enabled)
        }
        .font(.subheadline)
        .padding(.vertical, 11)
    }
}
