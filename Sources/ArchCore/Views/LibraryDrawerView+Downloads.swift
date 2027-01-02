import AppKit
import SwiftUI

extension LibraryDrawerView {
    // MARK: - Downloads Panel (#77)

    internal var downloadsLibraryPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L10n.tr("ダウンロード"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.drawerInk.opacity(0.94))

                if store.activeDownloadCount > 0 {
                    Text(L10n.tr("\(store.activeDownloadCount) 件進行中"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.drawerAccent(RGBAColor(red: 0.56, green: 0.72, blue: 1.0)))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.drawerInk.opacity(0.08), in: Capsule())
                }

                Spacer()

                if store.downloads.contains(where: { $0.status.isTerminal }) {
                    Button(L10n.tr("完了済みをクリア")) {
                        store.clearCompletedDownloads()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.drawerInk.opacity(0.68))
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 20)
            .padding(.bottom, 12)

            Divider()
                .opacity(0.2)

            if store.downloads.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(Color.drawerInk.opacity(0.32))
                    Text(L10n.tr("ダウンロード履歴はまだありません"))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Color.drawerInk.opacity(0.62))
                    Text(L10n.tr("Web ページ上の PDF・ZIP・画像などのリンクをクリックすると ~/Downloads へ保存されます。"))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.drawerInk.opacity(0.42))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 320)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(store.downloads) { item in
                            downloadRow(item)
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private func downloadRow(_ item: DownloadItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                downloadStatusIcon(item.status)
                    .frame(width: 24, height: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.filename)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.drawerInk.opacity(0.94))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text(downloadSubtitle(for: item))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.drawerInk.opacity(0.56))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 8)

                downloadActions(for: item)
            }

            if item.status == .downloading {
                if item.totalBytes > 0 {
                    ProgressView(value: item.fractionCompleted, total: 1.0)
                        .progressViewStyle(.linear)
                        .tint(Color(red: 0.52, green: 0.72, blue: 1.0))
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(Color(red: 0.52, green: 0.72, blue: 1.0))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.drawerInk.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.drawerInk.opacity(0.08), lineWidth: 0.75)
        )
    }

    @ViewBuilder
    private func downloadStatusIcon(_ status: DownloadStatus) -> some View {
        switch status {
        case .downloading:
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(Color.drawerAccent(RGBAColor(red: 0.52, green: 0.72, blue: 1.0)))
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 17))
                .foregroundStyle(.orange)
        case .cancelled:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(Color.drawerInk.opacity(0.45))
        }
    }

    @ViewBuilder
    private func downloadActions(for item: DownloadItem) -> some View {
        HStack(spacing: 6) {
            switch item.status {
            case .downloading:
                Button {
                    store.cancelDownload(id: item.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.drawerInk.opacity(0.75))
                        .frame(width: 24, height: 24)
                        .background(Color.drawerInk.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .help(L10n.tr("ダウンロードを中止"))

            case .completed:
                Button {
                    store.openDownload(id: item.id)
                } label: {
                    Image(systemName: "doc")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.drawerInk.opacity(0.84))
                        .frame(width: 26, height: 24)
                        .background(Color.drawerInk.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help(L10n.tr("ファイルを開く"))

                Button {
                    store.revealDownloadInFinder(id: item.id)
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.drawerInk.opacity(0.84))
                        .frame(width: 26, height: 24)
                        .background(Color.drawerInk.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help(L10n.tr("Finderで表示"))

            case .failed, .cancelled:
                if item.canRetry {
                    Button {
                        store.retryDownload(id: item.id)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.drawerInk.opacity(0.88))
                            .frame(width: 26, height: 24)
                            .background(Color.drawerInk.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("再試行"))
                }

                Button {
                    store.removeDownload(id: item.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.drawerInk.opacity(0.58))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("一覧から削除"))
            }
        }
    }

    private func downloadSubtitle(for item: DownloadItem) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        formatter.countStyle = .file

        switch item.status {
        case .downloading:
            let recv = formatter.string(fromByteCount: item.receivedBytes)
            if item.totalBytes > 0 {
                let total = formatter.string(fromByteCount: item.totalBytes)
                let pct = Int((item.fractionCompleted * 100).rounded())
                return "\(recv) / \(total) (\(pct)%)"
            }
            return L10n.tr("\(recv) ダウンロード中…")
        case .completed:
            let sizeText = item.totalBytes > 0
                ? formatter.string(fromByteCount: item.totalBytes)
                : (item.receivedBytes > 0 ? formatter.string(fromByteCount: item.receivedBytes) : L10n.tr("完了"))
            if let host = item.sourceURL?.host {
                return L10n.tr("\(sizeText) ・ \(host)")
            }
            return sizeText
        case .failed(let reason):
            return L10n.tr("失敗: \(reason)")
        case .cancelled:
            return L10n.tr("中断されました")
        }
    }
}
