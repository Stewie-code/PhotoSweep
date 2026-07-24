import SwiftUI

struct ReviewDeletionView: View {
    @EnvironmentObject private var store: PhotoLibraryStore
    @State private var showConfirmation = false
    @State private var confirmationIDs: Set<String> = []
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []

    private let columns = [
        GridItem(.adaptive(minimum: 104), spacing: 10)
    ]

    var body: some View {
        let pendingItems = store.pendingDeletionItems
        let currentPendingIDs = Set(pendingItems.map(\.id))
        let currentSelectedIDs = selectedIDs.intersection(
            currentPendingIDs
        )
        let allPendingItemsAreSelected =
            !currentPendingIDs.isEmpty
            && currentSelectedIDs == currentPendingIDs

        VStack(spacing: 0) {
            if pendingItems.isEmpty {
                ContentUnavailableView(
                    "待删除列表是空的",
                    systemImage: "trash.slash",
                    description: Text("上划照片后，它会先出现在这里。")
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Label(
                            "上划并不会立刻删除。点照片可直接恢复；也可以点右上角“选择”后批量恢复或删除。",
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

                        if isSelecting {
                            HStack {
                                Text("已选择 \(currentSelectedIDs.count) 张")
                                Spacer()
                                Button(
                                    allPendingItemsAreSelected
                                        ? "取消全选"
                                        : "全选"
                                ) {
                                    if allPendingItemsAreSelected {
                                        selectedIDs.removeAll()
                                    } else {
                                        selectedIDs = currentPendingIDs
                                    }
                                }
                                .disabled(!canModifyPendingItems)
                            }
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 4)
                        }

                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(pendingItems) { item in
                                let isSelected = currentSelectedIDs.contains(
                                    item.id
                                )

                                ZStack(alignment: .topTrailing) {
                                    PhotoThumbnailView(
                                        item: item,
                                        libraryRevision: store.libraryRevision,
                                        size: CGSize(width: 104, height: 122),
                                        actionAccessibilityLabel:
                                            item.originalFilename ?? "照片",
                                        actionAccessibilityValue:
                                            isSelecting
                                                ? (
                                                    isSelected
                                                        ? "已选择"
                                                        : "未选择"
                                                )
                                                : "点按恢复",
                                        actionAccessibilityHint:
                                            isSelecting
                                                ? "双击切换选择状态"
                                                : "双击将照片恢复为保留"
                                    ) {
                                        if isSelecting {
                                            toggleSelection(
                                                for: item.id,
                                                validIDs: currentPendingIDs
                                            )
                                        } else {
                                            store.keepPendingItem(item)
                                        }
                                    }
                                    .clipShape(
                                        RoundedRectangle(cornerRadius: 14)
                                    )
                                    .opacity(
                                        isSelecting && !isSelected ? 0.68 : 1
                                    )
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 14)
                                            .stroke(
                                                isSelected
                                                    ? Color.white
                                                    : Color.clear,
                                                lineWidth: 3
                                            )
                                    }

                                    if isSelecting {
                                        Image(
                                            systemName: isSelected
                                                ? "checkmark.circle.fill"
                                                : "circle"
                                        )
                                        .font(.title2.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .shadow(
                                            color: .black.opacity(0.65),
                                            radius: 3,
                                            y: 1
                                        )
                                        .padding(7)
                                        .accessibilityHidden(true)
                                        .allowsHitTesting(false)
                                    } else {
                                        Image(
                                            systemName:
                                                "arrow.uturn.backward.circle.fill"
                                        )
                                        .font(.title3)
                                        .foregroundStyle(
                                            .white,
                                            Color.keepGreen
                                        )
                                        .padding(6)
                                        .accessibilityHidden(true)
                                        .allowsHitTesting(false)
                                    }

                                    if item.isLivePhoto {
                                        Image(systemName: "livephoto")
                                            .font(.caption.bold())
                                            .foregroundStyle(.white)
                                            .padding(7)
                                            .background(
                                                .black.opacity(0.55),
                                                in: Capsule()
                                            )
                                            .padding(6)
                                            .frame(
                                                maxWidth: .infinity,
                                                maxHeight: .infinity,
                                                alignment: .bottomLeading
                                            )
                                            .accessibilityHidden(true)
                                            .allowsHitTesting(false)
                                    }
                                }
                            }
                        }
                        .disabled(
                            !store.isProgressPersistenceAvailable
                                || store.isLoadingLibrary
                                || store.isDeletingPhotos
                        )
                    }
                    .padding(20)
                }

                Group {
                    if isSelecting {
                        selectionActionBar(
                            selectedIDs: currentSelectedIDs
                        )
                    } else {
                        defaultActionBar(
                            pendingIDs: currentPendingIDs
                        )
                    }
                }
                .padding(20)
                .background(.ultraThinMaterial)
            }
        }
        .background(Color.appBackground.ignoresSafeArea())
        .navigationTitle("待删除")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(isSelecting ? "完成" : "选择") {
                    isSelecting.toggle()
                    selectedIDs.removeAll()
                }
                .disabled(
                    !isSelecting
                        && (
                            !canModifyPendingItems
                                || currentPendingIDs.isEmpty
                        )
                )
            }
        }
        .onChange(of: currentPendingIDs) { _, currentIDs in
            selectedIDs.formIntersection(currentIDs)
            confirmationIDs.formIntersection(currentIDs)
            if showConfirmation && confirmationIDs.isEmpty {
                showConfirmation = false
            }
            if currentIDs.isEmpty {
                isSelecting = false
            }
        }
        .confirmationDialog(
            "删除这 \(confirmationIDs.count) 个项目？",
            isPresented: $showConfirmation,
            titleVisibility: .visible
        ) {
            Button("继续并查看系统确认", role: .destructive) {
                store.deletePendingPhotos(withIDs: confirmationIDs)
            }
            .disabled(
                confirmationIDs.isEmpty || !canModifyPendingItems
            )
            Button("取消", role: .cancel) {}
        } message: {
            Text("系统接下来会显示最终确认；开启 iCloud 照片时，删除会同步到其他设备。")
        }
    }

    private var canModifyPendingItems: Bool {
        store.isProgressPersistenceAvailable
            && !store.isLoadingLibrary
            && !store.isDeletingPhotos
    }

    private func defaultActionBar(
        pendingIDs: Set<String>
    ) -> some View {
        VStack(spacing: 8) {
            Button(role: .destructive) {
                prepareDeletion(for: pendingIDs)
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
            .disabled(!canModifyPendingItems)

            deletionFootnote
        }
    }

    private func selectionActionBar(
        selectedIDs: Set<String>
    ) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    store.keepPendingItems(withIDs: selectedIDs)
                } label: {
                    Label(
                        "恢复 \(selectedIDs.count)",
                        systemImage: "arrow.uturn.backward"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(
                    PrimaryButtonStyle(
                        tint: .white,
                        foreground: .black
                    )
                )
                .disabled(
                    selectedIDs.isEmpty
                        || !canModifyPendingItems
                )

                Button(role: .destructive) {
                    prepareDeletion(for: selectedIDs)
                } label: {
                    Label(
                        "删除 \(selectedIDs.count)",
                        systemImage: "trash"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(
                    PrimaryButtonStyle(
                        tint: .deleteRed,
                        foreground: .white
                    )
                )
                .disabled(
                    selectedIDs.isEmpty
                        || !canModifyPendingItems
                )
            }

            deletionFootnote
        }
    }

    private var deletionFootnote: some View {
        Text("删除后会进入系统照片 App 的“最近删除”")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func toggleSelection(
        for itemID: String,
        validIDs: Set<String>
    ) {
        guard canModifyPendingItems, validIDs.contains(itemID) else {
            return
        }
        if selectedIDs.contains(itemID) {
            selectedIDs.remove(itemID)
        } else {
            selectedIDs.insert(itemID)
        }
    }

    private func prepareDeletion(for requestedIDs: Set<String>) {
        guard canModifyPendingItems, !requestedIDs.isEmpty else { return }
        confirmationIDs = requestedIDs
        showConfirmation = true
    }
}
