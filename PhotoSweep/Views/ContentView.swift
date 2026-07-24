import Photos
import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject private var store: PhotoLibraryStore
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("PhotoSweep.hasCompletedOnboarding.v1")
    private var hasCompletedOnboarding = false
    @State private var isShowingTutorial = false

    var body: some View {
        Group {
            if hasCompletedOnboarding {
                NavigationStack {
                    Group {
                        if store.canReadLibrary {
                            PhotoDeckHomeView {
                                isShowingTutorial = true
                            }
                        } else {
                            PermissionView(
                                status: store.authorizationStatus
                            ) {
                                isShowingTutorial = true
                            }
                        }
                    }
                    .background(Color.appBackground.ignoresSafeArea())
                    .toolbarColorScheme(.dark, for: .navigationBar)
                }
            } else {
                OnboardingView {
                    hasCompletedOnboarding = true
                }
            }
        }
        .background(Color.appBackground.ignoresSafeArea())
        .fullScreenCover(isPresented: $isShowingTutorial) {
            OnboardingView(isReplay: true) {
                isShowingTutorial = false
            }
        }
        .task {
            store.startIfNeeded()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                store.startIfNeeded()
            } else if newPhase == .background {
                store.saveProgressImmediately()
            }
        }
        .alert(
            "出现问题",
            isPresented: Binding(
                get: { store.errorMessage != nil },
                set: { if !$0 { store.errorMessage = nil } }
            )
        ) {
            Button("好", role: .cancel) {
                store.errorMessage = nil
            }
        } message: {
            Text(store.errorMessage ?? "")
        }
        .alert(
            "操作完成",
            isPresented: Binding(
                get: { store.completionMessage != nil },
                set: { if !$0 { store.completionMessage = nil } }
            )
        ) {
            Button("好", role: .cancel) {
                store.completionMessage = nil
            }
        } message: {
            Text(store.completionMessage ?? "")
        }
    }
}

private struct PermissionView: View {
    @EnvironmentObject private var store: PhotoLibraryStore
    let status: PHAuthorizationStatus
    let onShowTutorial: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            ZStack {
                Circle()
                    .fill(Color.accentCyan.opacity(0.14))
                    .frame(width: 112, height: 112)
                Image(systemName: "rectangle.stack.badge.play")
                    .font(.system(size: 46, weight: .medium))
                    .foregroundStyle(Color.accentCyan)
            }

            VStack(spacing: 10) {
                Text("一张一张，轻松整理")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .multilineTextAlignment(.center)
                Text("照片可随机或按拍摄时间出现。左右滑保留，上划加入待删除；Live Photo 和 EXIF 信息都会保留显示。")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
            }

            if status == .denied || status == .restricted {
                Button("前往设置") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    UIApplication.shared.open(url)
                }
                .buttonStyle(PrimaryButtonStyle())
            } else {
                Button("选择照片权限") {
                    store.requestAccess()
                }
                .buttonStyle(PrimaryButtonStyle())
            }

            Label("删除前还会有待删除列表和系统确认", systemImage: "checkmark.shield")
                .font(.footnote)
                .foregroundStyle(.secondary)

            Button("重新查看新手教程") {
                onShowTutorial()
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color.accentCyan)

            Spacer()
        }
        .padding(28)
        .navigationTitle("照片清理")
    }
}

private struct PhotoDeckHomeView: View {
    @EnvironmentObject private var store: PhotoLibraryStore
    @Environment(\.scenePhase) private var scenePhase
    let onShowTutorial: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            if store.isLimited {
                Label(
                    "当前只会显示你授权的照片",
                    systemImage: "hand.raised.fill"
                )
                .font(.caption)
                .foregroundStyle(Color.accentCyan)
            }

            Group {
                if store.isLoadingLibrary {
                    loadingState
                } else if let item = store.currentItem {
                    PhotoCardView(item: item) { decision in
                        store.decideCurrentPhoto(decision)
                    }
                    .id(item.id)
                } else {
                    finishedState
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .task(id: mediaPreloadItemIDs) {
            PhotoMediaPipeline.shared.prepare(items: mediaPreloadItems)
        }
        .onDisappear {
            PhotoMediaPipeline.shared.prepare(items: [])
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                PhotoMediaPipeline.shared.prepare(items: mediaPreloadItems)
            } else if newPhase == .background {
                PhotoMediaPipeline.shared.prepare(items: [])
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                orderMenu
            }

            ToolbarItem(placement: .principal) {
                Text("剩余 \(store.remainingCount) 张")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    onShowTutorial()
                } label: {
                    Image(systemName: "questionmark.circle")
                }
                .accessibilityLabel("查看新手教程")
            }

            ToolbarItemGroup(placement: .bottomBar) {
                NavigationLink {
                    ReviewDeletionView()
                } label: {
                    Label(
                        "\(store.pendingDeletionIDs.count)",
                        systemImage: "trash"
                    )
                }
                .disabled(store.pendingDeletionIDs.isEmpty)

                Spacer()

                Button {
                    store.undoLastDecision()
                } label: {
                    Label("撤回", systemImage: "arrow.uturn.backward")
                }
                .disabled(!store.canUndo)
            }
        }
    }

    private var mediaPreloadItems: [PhotoDeckItem] {
        guard !store.deck.isEmpty else { return [] }

        let lowerBound = store.currentIndex
        let upperBound = min(
            store.deck.count - 1,
            store.currentIndex + PhotoMediaPipeline.preheatItemCount - 1
        )
        guard lowerBound <= upperBound else { return [] }
        return Array(store.deck[lowerBound...upperBound])
    }

    private var mediaPreloadItemIDs: [String] {
        mediaPreloadItems.map(\.id)
    }

    private var orderMenu: some View {
        Menu {
            Picker(
                "照片顺序",
                selection: Binding(
                    get: { store.deckOrder },
                    set: { store.setDeckOrder($0) }
                )
            ) {
                ForEach(PhotoDeckOrder.allCases) { order in
                    Label(order.menuTitle, systemImage: order.systemImage)
                        .tag(order)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: store.deckOrder.systemImage)
                    .font(.caption2.weight(.semibold))
                Text(store.deckOrder.title)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color.accentCyan)
        }
    }

    private var loadingState: some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
                .tint(Color.accentCyan)
            Text(
                store.deckOrder == .random
                    ? "正在准备随机照片顺序…"
                    : "正在按拍摄时间排列照片…"
            )
                .foregroundStyle(.secondary)
        }
    }

    private var finishedState: some View {
        VStack(spacing: 20) {
            Spacer()

            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 62))
                .foregroundStyle(Color.keepGreen)

            VStack(spacing: 7) {
                Text("这轮看完了")
                    .font(.title.bold())
                Text("已保留 \(store.keptCount) 张，待删除 \(store.pendingDeletionIDs.count) 张。")
                    .foregroundStyle(.secondary)
            }

            if !store.pendingDeletionIDs.isEmpty {
                NavigationLink {
                    ReviewDeletionView()
                } label: {
                    Label("检查待删除照片", systemImage: "trash")
                }
                .buttonStyle(
                    PrimaryButtonStyle(tint: .deleteRed, foreground: .white)
                )
            }

            Button("检查新加入的照片") {
                store.refreshForNewPhotos()
            }
            .buttonStyle(.bordered)
            .tint(.white)

            Button("重新查看已保留照片") {
                store.reviewKeptPhotosAgain()
            }
            .font(.footnote)
            .foregroundStyle(.secondary)

            Spacer()
        }
        .multilineTextAlignment(.center)
        .padding(22)
    }
}
