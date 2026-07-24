import SwiftUI
import UIKit

struct OnboardingView: View {
    let isReplay: Bool
    let onComplete: () -> Void

    @State private var selectedPage = 0

    init(
        isReplay: Bool = false,
        onComplete: @escaping () -> Void
    ) {
        self.isReplay = isReplay
        self.onComplete = onComplete
    }

    var body: some View {
        ZStack {
            Color.appBackground
                .ignoresSafeArea()

            VStack(spacing: 0) {
                header

                TabView(selection: $selectedPage) {
                    ForEach(Array(pages.enumerated()), id: \.offset) { index, page in
                        OnboardingPageView(
                            page: page,
                            isActive: selectedPage == index
                        )
                            .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))

                controls
            }
        }
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack {
            Text("PhotoSweep")
                .font(.headline.weight(.bold))

            Spacer()

            Button(isReplay ? "关闭" : "跳过") {
                onComplete()
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.white)
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private var controls: some View {
        VStack(spacing: 18) {
            HStack(spacing: 8) {
                ForEach(pages.indices, id: \.self) { index in
                    Capsule()
                        .fill(
                            index == selectedPage
                                ? Color.white
                                : Color.white.opacity(0.18)
                        )
                        .frame(
                            width: index == selectedPage ? 24 : 8,
                            height: 8
                        )
                }
            }
            .animation(.easeInOut(duration: 0.2), value: selectedPage)
            .accessibilityHidden(true)

            Button {
                if selectedPage == pages.count - 1 {
                    onComplete()
                } else {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        selectedPage += 1
                    }
                }
            } label: {
                Text(
                    selectedPage == pages.count - 1
                        ? (isReplay ? "完成" : "开始使用")
                        : "下一步"
                )
            }
            .buttonStyle(
                PrimaryButtonStyle(tint: .white, foreground: .black)
            )
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 14)
    }

    private var pages: [OnboardingPage] {
        [
            OnboardingPage(
                artwork: .library,
                tint: .white,
                eyebrow: "欢迎使用",
                title: "一张一张，轻松整理",
                message: "照片可以随机出现，也可以按拍摄时间查看。Live Photo 和详细 EXIF 都会正常显示。",
                tips: [
                    OnboardingTip(
                        systemImage: "shuffle",
                        text: "随机顺序或拍摄时间顺序",
                        tint: .white
                    ),
                    OnboardingTip(
                        systemImage: "livephoto",
                        text: "支持 Live Photo 与拍摄参数",
                        tint: .white
                    )
                ]
            ),
            OnboardingPage(
                artwork: .privacy,
                tint: .white,
                eyebrow: "隐私保护",
                title: "你的照片，由你掌控",
                message: "照片整理与 EXIF 解析仅在你的设备上完成，PhotoSweep 的开发者无法查看你的照片。",
                tips: [
                    OnboardingTip(
                        systemImage: "iphone",
                        text: "在设备上处理",
                        tint: .keepGreen
                    ),
                    OnboardingTip(
                        systemImage: "xmark.circle.fill",
                        text: "开发者无法查看照片",
                        tint: .deleteRed
                    ),
                    OnboardingTip(
                        systemImage: "network",
                        text: "系统服务按需联网",
                        tint: .white
                    )
                ],
                footnote: "部分功能可能使用网络；在设备上开启“优化 iPhone 储存空间”后，PhotoSweep 会在需要时从 iCloud 下载尚未保存在设备上的照片原件；查看拍摄地点时，地图服务也可能联网。使用 iCloud 照片时，删除操作会同步到你的其他设备。"
            ),
            OnboardingPage(
                artwork: .gestures,
                tint: .keepGreen,
                eyebrow: "轻扫操作",
                title: "左右保留，上划待删除",
                message: "每次只处理眼前这一张。左滑或右滑都会保留，上划则加入待删除列表。",
                tips: [
                    OnboardingTip(
                        systemImage: "arrow.left.and.right",
                        text: "左右滑：保留并查看下一张",
                        tint: .keepGreen
                    ),
                    OnboardingTip(
                        systemImage: "arrow.up",
                        text: "上划：加入待删除列表",
                        tint: .deleteRed
                    )
                ]
            ),
            OnboardingPage(
                artwork: .swipeLeft,
                tint: .keepGreen,
                eyebrow: "左滑操作",
                title: "向左滑，保留照片",
                message: "向左轻扫照片，保留当前照片并查看下一张。",
                tips: []
            ),
            OnboardingPage(
                artwork: .swipeRight,
                tint: .keepGreen,
                eyebrow: "右滑操作",
                title: "向右滑，保留照片",
                message: "向右轻扫照片，也会保留当前照片并查看下一张。",
                tips: []
            ),
            OnboardingPage(
                artwork: .swipeUp,
                tint: .deleteRed,
                eyebrow: "上划操作",
                title: "向上划，加入待删除",
                message: "向上轻扫照片，只会加入待删除列表，不会立即删除。",
                tips: []
            ),
            OnboardingPage(
                artwork: .safety,
                tint: .white,
                eyebrow: "删除保护",
                title: "随时撤回，确认后再删除",
                message: "误划时，点右下角的撤回即可返回上一张；点左下角的垃圾桶可以检查待删除列表，不会立即删除照片。",
                tips: [
                    OnboardingTip(
                        systemImage: "arrow.uturn.backward",
                        text: "右下角撤回：撤销上一次操作",
                        tint: .white
                    ),
                    OnboardingTip(
                        systemImage: "trash",
                        text: "左下角垃圾桶：检查待删除照片",
                        tint: .deleteRed
                    ),
                    OnboardingTip(
                        systemImage: "checkmark.shield.fill",
                        text: "系统确认后才移入“最近删除”",
                        tint: .keepGreen
                    )
                ]
            )
        ]
    }
}

private struct OnboardingPageView: View {
    let page: OnboardingPage
    let isActive: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                OnboardingArtwork(
                    kind: page.artwork,
                    tint: page.tint,
                    isActive: isActive
                )
                    .accessibilityHidden(true)

                VStack(spacing: 10) {
                    Text(page.eyebrow)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(page.tint)
                        .textCase(.uppercase)

                    Text(page.title)
                        .font(
                            .system(
                                .largeTitle,
                                design: .rounded,
                                weight: .bold
                            )
                        )
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.85)

                    Text(page.message)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(4)
                }

                VStack(spacing: 10) {
                    ForEach(page.tips) { tip in
                        HStack(spacing: 13) {
                            Image(systemName: tip.systemImage)
                                .font(.headline)
                                .foregroundStyle(tip.tint)
                                .frame(width: 26)

                            Text(tip.text)
                                .font(.subheadline.weight(.medium))

                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 15)
                        .padding(.vertical, 13)
                        .background(
                            Color.white.opacity(0.055),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                    }
                }

                if let footnote = page.footnote {
                    Text(footnote)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                        .padding(.horizontal, 8)
                }
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 24)
            .padding(.top, contentTopPadding)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
    }

    private var contentTopPadding: CGFloat {
        switch page.artwork {
        case .gestures:
            38
        default:
            14
        }
    }
}

private struct OnboardingArtwork: View {
    let kind: OnboardingArtworkKind
    let tint: Color
    let isActive: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(tint.opacity(0.13))
                .frame(
                    width: backgroundCircleSize,
                    height: backgroundCircleSize
                )
                .offset(y: backgroundCircleYOffset)

            artwork
        }
        .frame(height: artworkHeight)
    }

    private var backgroundCircleSize: CGFloat {
        switch kind {
        case .swipeLeft, .swipeRight, .swipeUp:
            380
        default:
            270
        }
    }

    private var artworkHeight: CGFloat {
        switch kind {
        case .swipeLeft, .swipeRight, .swipeUp:
            430
        default:
            236
        }
    }

    private var backgroundCircleYOffset: CGFloat {
        switch kind {
        case .gestures:
            -24
        default:
            0
        }
    }

    @ViewBuilder
    private var artwork: some View {
        switch kind {
        case .privacy:
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(Color.cardBackground)
                    .frame(width: 166, height: 184)
                    .overlay {
                        Image(systemName: "photo")
                            .font(.system(size: 54, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.72))
                    }

                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 54))
                    .foregroundStyle(Color.keepGreen)
                    .offset(x: 62, y: 70)

                Image(systemName: "icloud.and.arrow.down")
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .padding(10)
                    .background(Color.cardBackground, in: Circle())
                    .offset(x: -72, y: -74)
            }

        case .library:
            ZStack {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(Color.cardBackground.opacity(0.72))
                    .frame(width: 160, height: 178)
                    .rotationEffect(.degrees(-8))
                    .offset(x: -22, y: -8)

                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(Color.cardBackground)
                    .frame(width: 166, height: 184)
                    .overlay {
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .stroke(Color.white.opacity(0.1), lineWidth: 1)
                    }

                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 66, weight: .medium))
                    .foregroundStyle(tint)
            }

        case .gestures:
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(Color.cardBackground)
                    .frame(width: 154, height: 188)
                    .overlay {
                        Image(systemName: "photo")
                            .font(.system(size: 54, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.76))
                    }

                Image(systemName: "arrow.left.circle.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(Color.keepGreen)
                    .offset(x: -104)

                Image(systemName: "arrow.right.circle.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(Color.keepGreen)
                    .offset(x: 104)

                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(Color.deleteRed)
                    .offset(y: -116)
            }
            .offset(y: -9)

        case .swipeLeft:
            AnimatedSwipeArtwork(direction: .left, isActive: isActive)

        case .swipeRight:
            AnimatedSwipeArtwork(direction: .right, isActive: isActive)

        case .swipeUp:
            AnimatedSwipeArtwork(direction: .up, isActive: isActive)

        case .safety:
            VStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color.cardBackground)
                    .frame(width: 172, height: 132)
                    .overlay {
                        Image(systemName: "photo")
                            .font(.system(size: 50, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.72))
                    }

                HStack(spacing: 66) {
                    ZStack(alignment: .topTrailing) {
                        Circle()
                            .fill(Color.cardBackground)
                            .frame(width: 52, height: 52)
                            .overlay {
                                Image(systemName: "trash.fill")
                                    .font(.system(size: 21, weight: .semibold))
                                    .foregroundStyle(Color.deleteRed)
                            }

                        Text("3")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .background(Color.deleteRed, in: Circle())
                            .offset(x: 5, y: -5)
                    }

                    Circle()
                        .fill(Color.cardBackground)
                        .frame(width: 52, height: 52)
                        .overlay {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 21, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                }
            }
        }
    }
}

private struct AnimatedSwipeArtwork: View {
    let direction: OnboardingSwipeDirection
    let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSwiping = false

    var body: some View {
        ZStack {
            swipeTrail

            ZStack {
                ZStack {
                    RoundedRectangle(cornerRadius: 38, style: .continuous)
                        .fill(Color.cardBackground)
                        .frame(width: 324, height: 390)
                        .overlay {
                            RoundedRectangle(cornerRadius: 38, style: .continuous)
                                .stroke(Color.white.opacity(0.1), lineWidth: 1)
                        }
                        .clipShape(
                            RoundedRectangle(cornerRadius: 38, style: .continuous)
                        )

                    Image(systemName: "photo")
                        .font(.system(size: 86, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.76))
                }
                .opacity(isSwiping ? 0.46 : 1)

                gestureBadge
            }
            .offset(isSwiping ? direction.cardOffset : .zero)
            .rotationEffect(isSwiping ? direction.cardRotation : .zero)

            touchIndicator
                .offset(
                    isSwiping
                        ? direction.touchEndOffset
                        : direction.touchStartOffset
                )
        }
        .allowsHitTesting(false)
        .task(id: isActive && !reduceMotion) {
            resetAnimation()
            guard isActive, !reduceMotion else { return }

            do {
                while !Task.isCancelled {
                    try await Task.sleep(nanoseconds: 550_000_000)
                    withAnimation(.easeInOut(duration: 0.78)) {
                        isSwiping = true
                    }

                    try await Task.sleep(nanoseconds: 980_000_000)
                    withAnimation(.easeOut(duration: 0.24)) {
                        isSwiping = false
                    }

                    try await Task.sleep(nanoseconds: 520_000_000)
                }
            } catch {
                resetAnimation()
            }
        }
    }

    private func resetAnimation() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            isSwiping = false
        }
    }

    @ViewBuilder
    private var swipeTrail: some View {
        switch direction {
        case .left, .right:
            Capsule()
                .fill(direction.tint.opacity(0.26))
                .frame(width: 220, height: 8)
                .offset(y: 145)
        case .up:
            Capsule()
                .fill(direction.tint.opacity(0.26))
                .frame(width: 8, height: 240)
        }
    }

    private var touchIndicator: some View {
        HDRHighlightDot()
            .frame(width: 18, height: 18)
            .overlay {
                Circle()
                    .stroke(direction.tint, lineWidth: 5)
                    .frame(width: 30, height: 30)
            }
            .shadow(color: direction.tint.opacity(0.5), radius: 10)
    }

    private var gestureBadge: some View {
        Label(direction.badgeTitle, systemImage: direction.badgeSystemImage)
            .font(.caption.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(direction.tint, in: Capsule())
            .offset(direction.badgeOffset)
            .scaleEffect(isSwiping ? 1 : 0.78)
            .opacity(isSwiping ? 1 : 0)
    }
}

private struct HDRHighlightDot: UIViewRepresentable {
    func makeUIView(context: Context) -> HDRHighlightUIView {
        HDRHighlightUIView()
    }

    func updateUIView(_ uiView: HDRHighlightUIView, context: Context) {}
}

private final class HDRHighlightUIView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        configureExtendedBrightness()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
    }

    private func configureExtendedBrightness() {
        guard
            let colorSpace = CGColorSpace(
                name: CGColorSpace.extendedLinearSRGB
            ),
            let hdrWhite = CGColor(
                colorSpace: colorSpace,
                components: [1.8, 1.8, 1.8, 1]
            )
        else {
            layer.backgroundColor = UIColor.white.cgColor
            return
        }

        layer.backgroundColor = hdrWhite

        if #available(iOS 26.0, *) {
            layer.preferredDynamicRange = .constrainedHigh
            layer.contentsHeadroom = 1.8
        } else {
            layer.wantsExtendedDynamicRangeContent = true
        }
    }
}

private enum OnboardingSwipeDirection {
    case left
    case right
    case up

    var tint: Color {
        switch self {
        case .left, .right:
            .keepGreen
        case .up:
            .deleteRed
        }
    }

    var cardOffset: CGSize {
        switch self {
        case .left:
            CGSize(width: -150, height: 0)
        case .right:
            CGSize(width: 150, height: 0)
        case .up:
            CGSize(width: 0, height: -170)
        }
    }

    var cardRotation: Angle {
        switch self {
        case .left:
            .degrees(-5)
        case .right:
            .degrees(5)
        case .up:
            .zero
        }
    }

    var touchStartOffset: CGSize {
        switch self {
        case .left, .right:
            CGSize(width: 0, height: 145)
        case .up:
            CGSize(width: 0, height: 145)
        }
    }

    var touchEndOffset: CGSize {
        switch self {
        case .left:
            CGSize(width: -110, height: 145)
        case .right:
            CGSize(width: 110, height: 145)
        case .up:
            CGSize(width: 0, height: -95)
        }
    }

    var badgeTitle: String {
        switch self {
        case .left, .right:
            "保留"
        case .up:
            "待删除"
        }
    }

    var badgeSystemImage: String {
        switch self {
        case .left, .right:
            "checkmark"
        case .up:
            "trash.fill"
        }
    }

    var badgeOffset: CGSize {
        switch self {
        case .left:
            CGSize(width: 110, height: -165)
        case .right:
            CGSize(width: -110, height: -165)
        case .up:
            CGSize(width: 0, height: 165)
        }
    }
}

private struct OnboardingPage {
    let artwork: OnboardingArtworkKind
    let tint: Color
    let eyebrow: String
    let title: String
    let message: String
    let tips: [OnboardingTip]
    var footnote: String? = nil
}

private struct OnboardingTip: Identifiable {
    let systemImage: String
    let text: String
    let tint: Color

    var id: String {
        "\(systemImage)-\(text)"
    }
}

private enum OnboardingArtworkKind {
    case privacy
    case library
    case gestures
    case swipeLeft
    case swipeRight
    case swipeUp
    case safety
}
