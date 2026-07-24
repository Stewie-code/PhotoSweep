import SwiftUI

struct ReviewDeletionView: View {
    @EnvironmentObject private var store: PhotoLibraryStore
    @State private var showConfirmation = false

    private let columns = [
        GridItem(.adaptive(minimum: 104), spacing: 10)
    ]

    var body: some View {
        VStack(spacing: 0) {
            if store.pendingDeletionItems.isEmpty {
                ContentUnavailableView(
                    "待删除列表是空的",
                    systemImage: "trash.slash",
                    description: Text("上划照片后，它会先出现在这里。")
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Label(
                            "上划并不会立刻删除。点照片可将它改为保留；确认后系统还会再询问一次。",
                            systemImage: "exclamationmark.shield"
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .cardStyle()

                        Label(
                            "如果开启了“iCloud 照片”，删除会同步到使用同一 Apple 账户的其他设备。",
                            systemImage: "icloud.and.arrow.down"
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.deleteRed)
                        .cardStyle()

                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(store.pendingDeletionItems) { item in
                                Button {
                                    store.keepPendingItem(item)
                                } label: {
                                    ZStack(alignment: .topTrailing) {
                                        PhotoThumbnailView(
                                            assetID: item.id,
                                            size: CGSize(width: 104, height: 122)
                                        )
                                        .clipShape(RoundedRectangle(cornerRadius: 14))

                                        Image(systemName: "arrow.uturn.backward.circle.fill")
                                            .font(.title3)
                                            .foregroundStyle(.white, Color.keepGreen)
                                            .padding(6)

                                        if item.isLivePhoto {
                                            Image(systemName: "livephoto")
                                                .font(.caption.bold())
                                                .foregroundStyle(.white)
                                                .padding(7)
                                                .background(.black.opacity(0.55), in: Capsule())
                                                .padding(6)
                                                .frame(
                                                    maxWidth: .infinity,
                                                    maxHeight: .infinity,
                                                    alignment: .bottomLeading
                                                )
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(
                                    "将\(item.originalFilename ?? "这张照片")改为保留"
                                )
                            }
                        }
                        .disabled(store.isDeletingPhotos)
                    }
                    .padding(20)
                }

                VStack(spacing: 8) {
                    Button(role: .destructive) {
                        showConfirmation = true
                    } label: {
                        Text(
                            store.isDeletingPhotos
                                ? "正在处理…"
                                : "删除 \(store.pendingDeletionCount) 个项目"
                        )
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(
                        PrimaryButtonStyle(tint: .deleteRed, foreground: .white)
                    )
                    .disabled(store.isDeletingPhotos)

                    Text("删除后会进入系统照片 App 的“最近删除”")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
                .background(.ultraThinMaterial)
            }
        }
        .background(Color.appBackground.ignoresSafeArea())
        .navigationTitle("待删除")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "删除这些照片？",
            isPresented: $showConfirmation,
            titleVisibility: .visible
        ) {
            Button("继续并查看系统确认", role: .destructive) {
                store.deletePendingPhotos()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("系统接下来会显示最终确认；开启 iCloud 照片时，删除会同步到其他设备。")
        }
    }
}
