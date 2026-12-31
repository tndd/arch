import AppKit
import SwiftUI

private enum FaviconCacheOnlyKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var faviconCacheOnly: Bool {
        get { self[FaviconCacheOnlyKey.self] }
        set { self[FaviconCacheOnlyKey.self] = newValue }
    }
}

public struct FaviconView: View {
    @Environment(\.faviconCacheOnly) private var cacheOnly
    public let host: String?
    public let iconURL: URL?
    public let fallbackText: String
    public let size: CGFloat
    public let isDarkBackground: Bool

    @State private var image: NSImage?
    @State private var imageKey: LoadKey?
    private var loadKey: LoadKey {
        LoadKey(host: host, iconURL: iconURL, isDark: isDarkBackground, nonce: refreshNonce)
    }
    @State private var refreshNonce: Int = 0

    public init(
        host: String?,
        iconURL: URL? = nil,
        fallbackText: String,
        size: CGFloat = 15,
        isDarkBackground: Bool = true
    ) {
        self.host = host
        self.iconURL = iconURL
        self.fallbackText = fallbackText
        self.size = size
        self.isDarkBackground = isDarkBackground
    }

    private struct LoadKey: Hashable {
        let host: String?
        let iconURL: URL?
        let isDark: Bool
        let nonce: Int
    }

    private var displayedImage: NSImage? {
        if let host, !host.isEmpty {
            if let cached = FaviconCache.shared.memoryCachedImage(forHost: host, iconURL: iconURL, isDarkBackground: isDarkBackground) {
                return cached
            }
        } else if let iconURL {
            if let cached = FaviconCache.shared.memoryCachedImage(forHost: "", iconURL: iconURL, isDarkBackground: isDarkBackground) {
                return cached
            }
        }
        return imageKey == loadKey ? image : nil
    }

    public var body: some View {
        Group {
            if let resolved = displayedImage {
                Image(nsImage: resolved)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
            } else {
                Text(String(fallbackText.prefix(1)).uppercased())
                    .font(.system(size: max(9, size * 0.62), weight: .semibold, design: .rounded))
                    .frame(width: size, height: size)
                    .background(.primary.opacity(0.14), in: RoundedRectangle(cornerRadius: size * 0.26))
            }
        }
        .task(id: cacheOnly ? nil : loadKey) {
            guard !cacheOnly else { return }
            let key = loadKey
            let resolvedHost = host ?? ""
            guard !resolvedHost.isEmpty || iconURL != nil else {
                image = nil
                return
            }
            // すでにメモリキャッシュに存在する場合は非同期ロードを即スキップ (#157)
            if FaviconCache.shared.memoryCachedImage(
                forHost: resolvedHost,
                iconURL: iconURL,
                isDarkBackground: isDarkBackground
            ) != nil {
                return
            }
            let loaded = await FaviconCache.shared.loadImage(forHost: resolvedHost, iconURL: iconURL, isDarkBackground: isDarkBackground)
            guard !Task.isCancelled, key == loadKey else { return }
            imageKey = key
            image = loaded
        }
        .onReceive(NotificationCenter.default.publisher(for: .archFaviconDidUpdate)) { notification in
            if let updatedHost = notification.object as? String,
               let currentHost = host?.lowercased(),
               updatedHost == currentHost {
                refreshNonce += 1
            }
        }
    }
}
