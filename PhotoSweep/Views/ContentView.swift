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
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 24) {
                    Spacer(minLength: 24)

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
                            guard let url = URL(
                                string: UIApplication.openSettingsURLString
                            ) else { return }
                            UIApplication.shared.open(url)
                        }
                        .buttonStyle(PrimaryButtonStyle())
                    } else {
                        Button("选择照片权限") {
                            store.requestAccess()
                        }
                        .buttonStyle(PrimaryButtonStyle())
                    }

                    Label(
                        "删除前还会有待删除列表和系统确认",
                        systemImage: "checkmark.shield"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                    Button("重新查看新手教程") {
                        onShowTutorial()
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.accentCyan)

                    Spacer(minLength: 24)
                }
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                .padding(28)
            }
        }
        .navigationTitle("照片清理")
    }
}

private struct PhotoDeckHomeView: View {
    @EnvironmentObject private var store: PhotoLibraryStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var isCardTransitioning = false
    let onShowTutorial: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            if store.isLimited {
                HStack(spacing: 8) {
                    Label(
                        "当前只会显示你授权的照片",
                        systemImage: "hand.raised.fill"
                    )
                    Spacer(minLength: 4)
                    Button("管理") {
                        presentLimitedLibraryPicker()
                    }
                    .fontWeight(.semibold)
                }
                .font(.caption)
                .foregroundStyle(Color.accentCyan)
            }

            Group {
                if store.isLoadingLibrary {
                    loadingState
                } else if let item = store.currentItem {
                    PhotoCardView(
                        item: item,
                        onDecision: { decision in
                            store.decideCurrentPhoto(
                                decision,
                                expectedItemID: item.id
                            )
                        },
                        onTransitionChanged: { isTransitioning in
                            isCardTransitioning = isTransitioning
                        }
                    )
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
            guard scenePhase == .active else { return }
            PhotoMediaPipeline.shared.prepare(items: mediaPreloadItems)
        }
        .onDisappear {
            PhotoMediaPipeline.shared.suspend()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                PhotoMediaPipeline.shared.prepare(items: mediaPreloadItems)
            } else if newPhase == .background {
                PhotoMediaPipeline.shared.suspend()
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                orderMenu
                    .disabled(isCardTransitioning)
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
                        "\(store.pendingDeletionCount)",
                        systemImage: "trash"
                    )
                }
                .disabled(store.pendingDeletionCount == 0 || isCardTransitioning)
                .accessibilityLabel("待删除照片")
                .accessibilityValue("\(store.pendingDeletionCount) 张")

                Spacer()

                Button {
                    store.undoLastDecision()
                } label: {
                    Label("撤回", systemImage: "arrow.uturn.backward")
                }
                .disabled(!store.canUndo || isCardTransitioning)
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

    private func presentLimitedLibraryPicker() {
        guard let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              let rootViewController = windowScene.windows
            .first(where: \.isKeyWindow)?
            .rootViewController else {
            return
        }

        var presenter = rootViewController
        while let presentedViewController = presenter.presentedViewController {
            presenter = presentedViewController
        }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: presenter)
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
                Text("照片已全部整理")
                    .font(.title.bold())
                Text("已保留 \(store.keptCount) 张，待删除 \(store.pendingDeletionCount) 张。")
                    .foregroundStyle(.secondary)
            }

            if store.pendingDeletionCount > 0 {
                NavigationLink {
                    ReviewDeletionView()
                } label: {
                    Label("检查待删除照片", systemImage: "trash")
                }
                .buttonStyle(
                    PrimaryButtonStyle(tint: .deleteRed, foreground: .white)
                )
            }

            Button("刷新") {
                store.refreshForNewPhotos()
            }
            .buttonStyle(.bordered)
            .tint(.white)

            Button {
                store.reviewKeptPhotosAgain()
            } label: {
                Label("再次整理已保留照片", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .tint(.white)

            Spacer()
        }
        .multilineTextAlignment(.center)
        .padding(22)
    }
}
