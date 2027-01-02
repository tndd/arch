import AppKit
import SwiftUI

internal struct WebCanvasSectionView: View {
    let store: BrowserStore

    var body: some View {
        let bezel = CGFloat(store.appearanceSettings.bezelThickness)
        let hasDRMBanner = store.activeDRMService != nil

        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                DRMBannerContainerView(store: store)

                // 左の面は常に載せたままにする。最後のタブを閉じても（全画面中も含む、#93）、
                // 分割を始めても、AppKit 側の土台を作り直さない。
                let split = store.activeSplit
                GeometryReader { geometry in
                    let available = max(0, geometry.size.width - SplitDividerView.width)
                    HStack(spacing: 0) {
                        WebPaneView(
                            store: store,
                            splitTabID: split?.leadingID,
                            warmingTabs: store.warmingManagedTabs,
                            cornerRadius: hasDRMBanner ? 0 : 8
                        )
                        .frame(width: split.map { available * $0.ratio } ?? geometry.size.width)

                        if let split {
                            SplitDividerView(store: store, totalWidth: available)
                            WebPaneView(
                                store: store,
                                splitTabID: split.trailingID,
                                warmingTabs: [],
                                cornerRadius: hasDRMBanner ? 0 : 8
                            )
                            .frame(width: available * (1 - split.ratio))
                        }
                    }
                }
            }

            // Floating Find-in-Page bar (Cmd+F)
            if store.find.isPresented {
                HStack {
                    Spacer()
                    FindInPageBarView(store: store)
                        .padding(.top, 10)
                        .padding(.trailing, 14)
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        // Subtle hairline border without .clipShape or .shadow offscreen render pass
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.black.opacity(store.activeSplit == nil ? 0.24 : 0), lineWidth: 0.75)
                .allowsHitTesting(false)
        )
        .padding(.top, bezel)
        .padding(.bottom, bezel)
        .padding(.trailing, bezel)
        .padding(.leading, store.isSidebarVisible ? 0 : bezel)
        .onAppear {
            store.ensureActiveTabLoaded()
        }
        .onChange(of: store.activeTabID) { _, _ in
            store.ensureActiveTabLoaded()
        }
        .onChange(of: store.activeSpaceID) { _, _ in
            store.ensureActiveTabLoaded()
        }
    }
}

internal struct PageLoadErrorOverlayView: View {
    let store: BrowserStore
    let tabID: UUID
    let cornerRadius: CGFloat
    @State private var isShowingDetails: Bool = false

    private var activeRuntime: TabRuntimeState? { store.runtimeState(for: tabID) }

    var body: some View {
        if let runtime = activeRuntime, let loadError = runtime.loadError {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor))

                VStack(spacing: 16) {
                    Image(systemName: loadError.iconName)
                        .font(.system(size: 38, weight: .light))
                        .foregroundStyle(.secondary)

                    VStack(spacing: 6) {
                        Text(loadError.title)
                            .font(store.appearanceSettings.uiFont(size: 18, role: .emphasis))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.center)

                        Text(loadError.message)
                            .font(store.appearanceSettings.uiFont(size: 13, role: .body))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 440)

                        if let urlString = loadError.url?.absoluteString, !urlString.isEmpty {
                            Text(urlString)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .frame(maxWidth: 460)
                                .padding(.top, 2)
                        }
                    }

                    HStack(spacing: 10) {
                        if runtime.canGoBack {
                            Button(L10n.string("menu.back")) {
                                store.selectTab(tabID)
                                store.goBack()
                            }
                            .buttonStyle(.bordered)
                        }

                        Button(L10n.tr("再読み込み")) {
                            store.selectTab(tabID)
                            store.reloadOrStop()
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                    }

                    DisclosureGroup(L10n.tr("詳細情報"), isExpanded: $isShowingDetails) {
                        Text(loadError.technicalDetail)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                            .padding(.top, 4)
                    }
                    .font(store.appearanceSettings.uiFont(size: 12, role: .body))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 440)
                }
                .padding(32)
            }
            .onChange(of: loadError) { _, _ in
                isShowingDetails = false
            }
        }
    }
}

internal struct TopProgressBarOverlayView: View {
    let store: BrowserStore
    let tabID: UUID

    private var activeRuntime: TabRuntimeState? { store.runtimeState(for: tabID) }

    var body: some View {
        if let runtime = activeRuntime, runtime.isLoading {
            ProgressLineView(progress: runtime.estimatedProgress)
                .frame(height: 2)
                .allowsHitTesting(false)
        }
    }
}

/// 読み込みの進みを示す線。SwiftUI に伸ばさせると窓全体を毎コマ更新するので、描画サーバーに任せる。
private struct ProgressLineView: NSViewRepresentable {
    let progress: Double

    func makeNSView(context: Context) -> ProgressLineNSView { ProgressLineNSView() }

    func updateNSView(_ nsView: ProgressLineNSView, context: Context) {
        nsView.progress = CGFloat(min(1, max(0.08, progress)))
    }
}

private final class ProgressLineNSView: NSView {
    private let line = CALayer()
    var progress: CGFloat = 0.08 {
        didSet { if progress != oldValue { place(animated: true) } }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        line.anchorPoint = .zero
        line.backgroundColor = NSColor.controlAccentColor.cgColor
        layer?.addSublayer(line)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        place(animated: false)
    }

    private func place(animated: Bool) {
        let size = CGRect(x: 0, y: 0, width: bounds.width * progress, height: bounds.height)
        guard line.bounds != size else { return }
        let from = (line.presentation() ?? line).bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.bounds = size
        if animated {
            let grow = CABasicAnimation(keyPath: "bounds")
            grow.fromValue = NSValue(rect: from)
            grow.duration = 0.15
            grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
            line.add(grow, forKey: "grow")
        }
        CATransaction.commit()
    }
}

internal struct DRMBannerContainerView: View {
    let store: BrowserStore

    var body: some View {
        if let match = store.activeDRMService {
            HStack(spacing: 10) {
                Image(systemName: "play.tv")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)

                Text(L10n.format("drm.bannerMessage", match.serviceName))
                    .font(store.appearanceSettings.uiFont(size: 11.5, role: .body))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                Button(L10n.string("context.openInSafari")) {
                    store.openCurrentInSafari()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)

                if let chromeName = MediaCompatibility.installedChromeName() {
                    Button(L10n.tr("\(chromeName) で開く")) {
                        store.openCurrentInChromium()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                Button {
                    store.dismissDRMBannerForCurrentSite()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.65))
                }
                .buttonStyle(.plain)
                .help(L10n.tr("\(match.domain) では表示しない"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(.sRGB, red: 0.14, green: 0.14, blue: 0.17, opacity: 1.0))
        }
    }
}

internal struct EmptyCanvasView: View {
    let store: BrowserStore

    var body: some View {
        let isDark = store.activeSpaceOutline.effectiveIsDark(isSystemDarkMode: store.isSystemDarkMode)
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(isDark ? Color.white.opacity(0.05) : Color.white.opacity(0.24))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.08), lineWidth: 0.75)
            )
    }
}
