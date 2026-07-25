import SwiftUI

struct PhotoCardView: View {
    let item: PhotoDeckItem
    let libraryRevision: Int
    let automaticallyPlaysLivePhoto: Bool
    let isInteractionEnabled: Bool
    let onDecision: (PhotoDecision) -> Void
    let onTransitionChanged: (Bool) -> Void

    @State private var offset: CGSize = .zero
    @State private var isFinishingGesture = false

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    PhotoMediaView(
                        item: item,
                        libraryRevision: libraryRevision,
                        automaticallyPlaysLivePhoto:
                            automaticallyPlaysLivePhoto
                    )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if item.isLivePhoto {
                        Label("LIVE", systemImage: "livephoto")
                            .font(.caption.bold())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(12)
                    }

                    gestureBadge
                }
                .layoutPriority(1)

                VStack(alignment: .leading, spacing: 10) {
                    PhotoMetadataView(
                        item: item,
                        libraryRevision: libraryRevision
                    )

                    Divider()
                        .overlay(Color.white.opacity(0.08))

                    HStack {
                        Label("左右滑保留", systemImage: "arrow.left.and.right")
                            .foregroundStyle(Color.keepGreen)
                        Spacer()
                        Label("上划删除", systemImage: "arrow.up")
                            .foregroundStyle(Color.deleteRed)
                    }
                    .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, max(24, proxy.safeAreaInsets.bottom + 20))
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .background(Color.cardBackground)
            .modifier(DeviceConcentricCardModifier())
            .shadow(color: .black.opacity(0.35), radius: 22, y: 10)
            .offset(offset)
            .rotationEffect(.degrees(Double(offset.width / 28)))
            .simultaneousGesture(dragGesture(containerSize: proxy.size))
            .animation(.interactiveSpring(response: 0.28, dampingFraction: 0.82), value: offset)
        }
        .modifier(
            PhotoCardAccessibilityActionsModifier(
                isEnabled: isInteractionEnabled,
                onKeep: {
                    finish(
                        .keep,
                        exitOffset: CGSize(width: 700, height: 0)
                    )
                },
                onDelete: {
                    finish(
                        .delete,
                        exitOffset: CGSize(width: 0, height: -900)
                    )
                }
            )
        )
        .onChange(of: isInteractionEnabled) { _, isEnabled in
            if !isEnabled && !isFinishingGesture {
                offset = .zero
            }
        }
    }

    @ViewBuilder
    private var gestureBadge: some View {
        if offset.height < -55 && abs(offset.height) > abs(offset.width) {
            SwipeBadge(
                title: "待删除",
                systemImage: "trash.fill",
                tint: .deleteRed
            )
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .transition(.scale.combined(with: .opacity))
        } else if abs(offset.width) > 55 {
            SwipeBadge(
                title: "保留",
                systemImage: "heart.fill",
                tint: .keepGreen
            )
            .padding(18)
            .frame(
                maxWidth: .infinity,
                maxHeight: .infinity,
                alignment: offset.width < 0 ? .topTrailing : .topLeading
            )
            .transition(.scale.combined(with: .opacity))
        }
    }

    private func dragGesture(containerSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 22)
            .onChanged { value in
                guard isInteractionEnabled, !isFinishingGesture else {
                    return
                }
                offset = value.translation
            }
            .onEnded { value in
                guard !isFinishingGesture else {
                    return
                }
                guard isInteractionEnabled else {
                    offset = .zero
                    return
                }

                let translation = value.predictedEndTranslation
                let upwardDelete = translation.height < -110
                    && abs(translation.height) > abs(translation.width) * 0.8
                let horizontalKeep = abs(translation.width) > 110
                    && abs(translation.width) > abs(translation.height) * 0.8

                if upwardDelete {
                    finish(
                        .delete,
                        exitOffset: CGSize(width: translation.width * 0.2, height: -containerSize.height - 160)
                    )
                } else if horizontalKeep {
                    let direction: CGFloat = translation.width < 0 ? -1 : 1
                    finish(
                        .keep,
                        exitOffset: CGSize(width: direction * (containerSize.width + 180), height: 0)
                    )
                } else {
                    offset = .zero
                }
            }
    }

    private func finish(_ decision: PhotoDecision, exitOffset: CGSize) {
        guard isInteractionEnabled, !isFinishingGesture else { return }
        isFinishingGesture = true
        onTransitionChanged(true)

        withAnimation(.easeIn(duration: 0.18)) {
            offset = exitOffset
        }

        Task {
            try? await Task.sleep(nanoseconds: 190_000_000)
            onDecision(decision)
            onTransitionChanged(false)
            offset = .zero
            isFinishingGesture = false
        }
    }
}

private struct PhotoCardAccessibilityActionsModifier: ViewModifier {
    let isEnabled: Bool
    let onKeep: () -> Void
    let onDelete: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content
                .accessibilityAction(named: "保留", onKeep)
                .accessibilityAction(named: "加入待删除", onDelete)
        } else {
            content
        }
    }
}

private struct DeviceConcentricCardModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .clipShape(
                    ConcentricRectangle(
                        corners: .concentric(minimum: .fixed(22))
                    )
                )
                .overlay {
                    ConcentricRectangle(
                        corners: .concentric(minimum: .fixed(22))
                    )
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
                }
        } else {
            content
                .clipShape(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                }
        }
    }
}

private struct SwipeBadge: View {
    let title: String
    let systemImage: String
    let tint: Color

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.title3.bold())
            .foregroundStyle(tint)
            .padding(.horizontal, 15)
            .padding(.vertical, 10)
            .background(.black.opacity(0.72), in: Capsule())
            .overlay {
                Capsule()
                    .stroke(tint, lineWidth: 2)
            }
    }
}
